;;; office-reader-word-dyn-test.el --- Tests for the word dynamic module  -*- lexical-binding: t; -*-

;; Loads the module built by `make module-word' (or
;;   cargo build --release --manifest-path rust/word-dyn/Cargo.toml)
;; and drives open, render, hit/caret, layout caret moves, Korean typing, bold, undo steps,
;; changed pages, save and reopen on test/fixtures/word/sample.docx.  The tests skip when the
;; module is not built, unless OFFICE_READER_REQUIRE_MODULES lists "word" (CI).

(require 'ert)
(require 'json)
(require 'cl-lib)

(defconst orwd-test--root
  (file-name-directory
   (directory-file-name
    (file-name-directory (or load-file-name buffer-file-name)))))

(defconst orwd-test--modules
  (list (expand-file-name (concat "lisp/office-reader-word-dyn" module-file-suffix)
                          orwd-test--root)
        (expand-file-name
         (concat "rust/word-dyn/target/release/liboffice_reader_word_dyn"
                 (if (eq system-type 'darwin) ".dylib" ".so"))
         orwd-test--root))
  "Where `make module-word' puts the module, then where cargo builds it.")

(defconst orwd-test--fixture
  (expand-file-name "test/fixtures/word/sample.docx" orwd-test--root))

(defconst orwd-test--width 1000)

(defun orwd-test--load ()
  "Load the word module, or skip unless OFFICE_READER_REQUIRE_MODULES lists word."
  (unless (featurep 'office-reader-word-dyn)
    (let ((module (cl-find-if #'file-exists-p orwd-test--modules)))
      (if (member "word" (split-string (or (getenv "OFFICE_READER_REQUIRE_MODULES") "")
                                       "[ ,]+" t))
          (should module)
        (unless module
          (ert-skip "office-reader-word-dyn is not built")))
      (module-load module))))

(defun orwd-test--png-size (png)
  "Pixel (WIDTH HEIGHT) from the IHDR chunk of PNG."
  (cl-flet ((be (i) (cl-loop for k from i below (+ i 4)
                             for v = (aref png k) then (+ (* v 256) (aref png k))
                             finally return v)))
    (list (be 16) (be 20))))

(defun orwd-test--para (doc prefix)
  "Position of the start of the first body paragraph of DOC starting with PREFIX."
  (let ((lines (split-string (office-reader-word-dyn-text doc) "\n")))
    (vector nil (vector (cl-position-if (lambda (l) (string-prefix-p prefix l)) lines)) 0)))

(defun orwd-test--with-char (pos ch)
  (vector (aref pos 0) (aref pos 1) ch))

(defun orwd-test--typing-steps (doc)
  (cl-count "Typing" (office-reader-word-dyn-undo-history doc) :test #'equal))

(ert-deftest orwd-open-render-outline ()
  (orwd-test--load)
  (let* ((doc (office-reader-word-dyn-open orwd-test--fixture))
         (pages (office-reader-word-dyn-page-count doc))
         (size (office-reader-word-dyn-page-size doc 0))
         (png (office-reader-word-dyn-render-page doc 1 orwd-test--width)))
    (should (>= pages 3))
    (should (> (car size) 500))
    (should-not (multibyte-string-p png))
    (should (string-prefix-p "\211PNG\r\n\032\n" png))
    (pcase-let ((`(,w ,h) (orwd-test--png-size png)))
      (should (= w orwd-test--width))
      (should (<= (abs (- h (* (cdr size) (/ orwd-test--width (car size))))) 1)))
    (should (equal (mapcar (lambda (h) (list (nth 0 h) (nth 1 h)))
                           (office-reader-word-dyn-outline doc))
                   '((1 "Summary") (1 "Background") (1 "Findings")
                     (2 "First finding") (1 "Recommendations"))))
    (should-error (office-reader-word-dyn-render-page doc pages 800))
    (should-not (office-reader-word-dyn-modified-p doc))))

(ert-deftest orwd-hit-caret-and-moves ()
  (orwd-test--load)
  (let* ((doc (office-reader-word-dyn-open orwd-test--fixture))
         (scale (/ orwd-test--width (car (office-reader-word-dyn-page-size doc 0))))
         (pos (orwd-test--with-char (orwd-test--para doc "한국어") 3))
         (rect (office-reader-word-dyn-caret-rect doc pos)))
    (should (= 0 (nth 0 rect)))
    (should (equal pos (office-reader-word-dyn-hit
                        doc 0 (* (+ (nth 1 rect) 0.5) scale)
                        (* (+ (nth 2 rect) (/ (nth 4 rect) 2.0)) scale)
                        orwd-test--width)))
    (office-reader-word-dyn-set-selection doc pos pos)
    (should (equal (orwd-test--with-char pos 4)
                   (office-reader-word-dyn-move-caret doc 'right 'char nil)))
    (should (equal (orwd-test--with-char pos 0)
                   (office-reader-word-dyn-move-caret doc 'left 'line nil)))
    (let ((end (office-reader-word-dyn-move-caret doc 'right 'word t)))
      (should (equal (cons (orwd-test--with-char pos 0) end)
                     (office-reader-word-dyn-selection doc)))
      (should (= 1 (length (office-reader-word-dyn-selection-rects
                            doc (orwd-test--with-char pos 0) end)))))
    (should-error (office-reader-word-dyn-move-caret doc 'up 'word nil))
    ;; Table cells: right from the end of A1 lands at the start of B1.
    (office-reader-word-dyn-execute doc "edit.find" "{\"text\": \"A1 cell\"}")
    (let ((a1-end (cdr (office-reader-word-dyn-selection doc))))
      (should (= 4 (length (aref a1-end 1))))
      (office-reader-word-dyn-set-selection doc a1-end a1-end)
      (let ((b1 (office-reader-word-dyn-move-caret doc 'right 'char nil)))
        (should (equal '(0 1 0) (list (aref (aref b1 1) 1) (aref (aref b1 1) 2) (aref b1 2))))))))

(ert-deftest orwd-korean-edit-undo-save-reopen ()
  (orwd-test--load)
  (let* ((doc (office-reader-word-dyn-open orwd-test--fixture))
         (korean (orwd-test--para doc "한국어"))
         (saved (make-temp-file "orwd-" nil ".docx")))
    (unwind-protect
        (progn
          (should (null (office-reader-word-dyn-changed-pages doc)))
          (office-reader-word-dyn-set-selection doc korean korean)
          (should (equal (orwd-test--with-char korean 6)
                         (office-reader-word-dyn-insert-text doc "한글 테스트")))
          (should (string-match-p "한글 테스트한국어" (office-reader-word-dyn-text doc)))
          (should (equal '(0) (office-reader-word-dyn-changed-pages doc)))
          (should (office-reader-word-dyn-modified-p doc))
          ;; Two words with a boundary between them are two undo steps.
          (office-reader-word-dyn-insert-text doc "가나")
          (office-reader-word-dyn-undo-boundary doc)
          (office-reader-word-dyn-insert-text doc "다라")
          (should (= 2 (orwd-test--typing-steps doc)))
          (should (office-reader-word-dyn-undo doc))
          (should (string-match-p "한글 테스트가나한국어" (office-reader-word-dyn-text doc)))
          (should (office-reader-word-dyn-redo doc))
          (should (string-match-p "가나다라한국어" (office-reader-word-dyn-text doc)))
          ;; Bold on the first two characters, through the JSON command surface.
          (office-reader-word-dyn-set-selection doc korean (orwd-test--with-char korean 2))
          (office-reader-word-dyn-execute doc "format.bold" nil)
          (should (eq t (plist-get (json-parse-string
                                    (office-reader-word-dyn-execute doc "format.state" "{}")
                                    :object-type 'plist :false-object nil)
                                   :bold)))
          (should (equal "Bold" (car (office-reader-word-dyn-undo-history doc))))
          (should (equal "format.bold" (office-reader-word-dyn-by-shortcut "Mod+B")))
          (should (= 685 (length (json-parse-string (office-reader-word-dyn-commands)))))
          (office-reader-word-dyn-save doc saved)
          (should-not (office-reader-word-dyn-modified-p doc))
          (let* ((again (office-reader-word-dyn-open saved))
                 (start (orwd-test--para again "한글")))
            (should (string-match-p "한글 테스트가나다라한국어" (office-reader-word-dyn-text again)))
            (office-reader-word-dyn-set-selection
             again (orwd-test--with-char start 1) (orwd-test--with-char start 1))
            (should (eq t (plist-get (json-parse-string
                                      (office-reader-word-dyn-execute again "format.state" nil)
                                      :object-type 'plist :false-object nil)
                                     :bold)))
            (should (string-prefix-p "\211PNG"
                                     (office-reader-word-dyn-render-page again 0 600))))
          (should-error (office-reader-word-dyn-execute doc "no.such" nil)))
      (delete-file saved))))

(ert-deftest orwd-render-view-rotates-and-inverts ()
  (orwd-test--load)
  (let* ((doc (office-reader-word-dyn-open orwd-test--fixture))
         (plain (office-reader-word-dyn-render-page doc 0 300))
         (turned (office-reader-word-dyn-render-page-view doc 0 300 270 nil))
         (dark (office-reader-word-dyn-render-page-view doc 0 300 0 t)))
    (should (equal plain (office-reader-word-dyn-render-page-view doc 0 300 0 nil)))
    (should (equal (orwd-test--png-size turned) (reverse (orwd-test--png-size plain))))
    (should (equal (orwd-test--png-size dark) (orwd-test--png-size plain)))
    (should-not (equal dark plain))))

;;; office-reader-word-dyn-test.el ends here
