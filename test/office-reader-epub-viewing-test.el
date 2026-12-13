;;; office-reader-epub-viewing-test.el --- EPUB parity features  -*- lexical-binding: t; -*-

;; Undo of structural edits, per-book view settings, progress, margins,
;; two-page spread, reader highlights and notes.  Helpers come from
;; office-reader-epub-test.el, which sorts (and so loads under `make test-elisp')
;; before this file; a second load of it would fail.

(require 'ert)
(require 'cl-lib)
(require 'office-reader-epub)
(require 'office-reader-epub-test)

(ert-deftest orepp-structural-edits-undo-and-redo-one-step-each ()
  (orep-test--require-module)
  (orep-test--with-places
    (orep-test--visiting (orep-test--copy "epub2.epub")
      (office-reader-toggle-read-only)
      (let ((pages (office-reader-page-count))
            (title (plist-get (office-reader-epub-dyn-metadata office-reader--doc) :title)))
        (office-reader-epub-edit-metadata "title" '("Undo me"))
        (office-reader-epub-goto 2)
        (orep-test--goto-text "Section 1.1")
        (office-reader-epub-split-chapter)
        (should (= (1+ pages) (office-reader-page-count)))
        (office-reader-epub-undo)
        (should (= pages (office-reader-page-count)))
        (should (equal '("Undo me")
                       (plist-get (office-reader-epub-dyn-metadata office-reader--doc) :title)))
        (office-reader-epub-redo)
        (should (= (1+ pages) (office-reader-page-count)))
        (should (string-match-p "\\`Section 1.1" (buffer-substring (point-min) (point-max))))
        (office-reader-epub-undo)
        (office-reader-epub-undo)
        (should (equal title (plist-get (office-reader-epub-dyn-metadata office-reader--doc) :title)))
        (should-error (office-reader-epub-undo) :type 'user-error)
        (office-reader-epub-redo)
        (should (equal '("Undo me")
                       (plist-get (office-reader-epub-dyn-metadata office-reader--doc) :title)))))))

(ert-deftest orepp-structural-edits-are-listed-in-the-undo-history ()
  (orep-test--require-module)
  (orep-test--with-places
    (orep-test--visiting (orep-test--copy "epub2.epub")
      (office-reader-toggle-read-only)
      (office-reader-epub-edit-metadata "title" '("Listed"))
      (let (offered)
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (_prompt choices &rest _) (setq offered (mapcar #'car choices))
                     (car (car (last choices))))))
          (office-reader-epub-undo-history))
        (should (cl-some (lambda (c) (string-match-p "Edit metadata" c)) offered))
        (should-not (equal '("Listed")
                           (plist-get (office-reader-epub-dyn-metadata office-reader--doc) :title)))))))

;;;; View settings, progress, spread, dictionary, spelling

(defmacro orepp--with-settings (&rest body)
  "Run BODY with fresh places and view settings files."
  (declare (indent 0))
  `(let ((office-reader-epub-settings-file (make-temp-file "orepp-settings" nil ".eld")))
     (unwind-protect (orep-test--with-places ,@body)
       (delete-file office-reader-epub-settings-file))))

(ert-deftest orepp-view-settings-are-remembered-per-book ()
  (orep-test--require-module)
  (orepp--with-settings
    (let ((one (orep-test--copy "epub2.epub"))
          (two (orep-test--copy "epub3-ko.epub")))
      (orep-test--visiting one
        (office-reader-epub-theme 'dark)
        (office-reader-epub-font-size-increase)
        (office-reader-epub-font-size-increase)
        (office-reader-epub-font-family "Courier")
        (office-reader-epub-line-spacing 3)
        (office-reader-epub-margin 6))
      (orep-test--visiting two
        (should (eq 'light office-reader-epub--theme))
        (should (= 0 left-margin-width)))
      (orep-test--visiting one
        (should (eq 'dark office-reader-epub--theme))
        (should (= 2 text-scale-mode-amount))
        (should (equal "Courier" (plist-get buffer-face-mode-face :family)))
        (should (= 3 line-spacing))
        (should (= 6 left-margin-width))
        (should (= 6 right-margin-width))
        (should (equal 6 (car (window-margins))))
        (office-reader-epub-theme 'light)
        (office-reader-epub-font-size-reset))
      (orep-test--visiting one
        (should (eq 'light office-reader-epub--theme))
        (should (= 0 text-scale-mode-amount))
        (should (= 6 left-margin-width)))
      (should (equal '(:theme light :scale 0 :family "Courier" :spacing 3 :margin 6
                       :flow paginated :columns 1 :max-width nil :justify nil :hyphenate nil
                       :colors nil)
                     (cdr (assoc (file-truename one) (office-reader-epub--read-settings))))))))

(ert-deftest orepp-progress-shows-in-the-mode-line-and-goto-percent-moves ()
  (orep-test--require-module)
  (orepp--with-settings
    (orep-test--visiting (orep-test--copy "epub2.epub")
      (should (= 4 (office-reader-page-count)))
      (should (< (office-reader-epub-progress) 0.01))
      (should (string-match-p " 0%%\\[" (office-reader-epub--mode-line)))
      (office-reader-epub-goto-percent 50)
      (should (= 2 office-reader-epub--chapter))
      (should (= 0.5 (office-reader-epub-progress)))
      (should (string-match-p " 50%%\\[" (office-reader-epub--mode-line)))
      (office-reader-epub-goto-percent 62.5)
      (should (= 2 office-reader-epub--chapter))
      (should (> (point) (car (office-reader-epub--chapter-bounds 2))))
      (should (< (abs (- 0.625 (office-reader-epub-progress (point)))) 0.05))
      (office-reader-epub-goto-percent 100)
      (should (= 3 office-reader-epub--chapter))
      (office-reader-epub-goto-percent 0)
      (should (= 0 office-reader-epub--chapter))
      (office-reader-epub-toggle-paginated)
      (office-reader-epub-goto-percent 75)
      (should (= 3 (office-reader-epub--chapter-at))))))

(ert-deftest orepp-two-page-spread-splits-the-window-and-follows ()
  (orep-test--require-module)
  (orepp--with-settings
    (orep-test--visiting (orep-test--copy "epub3-ko.epub")
      (delete-other-windows)
      (office-reader-epub-toggle-spread)
      (should follow-mode)
      (should (= 2 (length (get-buffer-window-list (current-buffer) nil t))))
      (let ((windows (window-list)))
        (should (<= (window-start (car windows)) (window-start (cadr windows)))))
      (office-reader-epub-toggle-spread)
      (should-not follow-mode)
      (should (= 1 (length (get-buffer-window-list (current-buffer) nil t)))))))

(ert-deftest orepp-dictionary-lookup-takes-the-selection-or-the-word-at-point ()
  (orep-test--require-module)
  (orepp--with-settings
    (orep-test--visiting (orep-test--copy "epub2.epub")
      (office-reader-epub-goto 2)
      (let (asked)
        (cl-letf (((symbol-function 'dictionary-search) (lambda (word &rest _) (setq asked word))))
          (orep-test--goto-text "Intro")
          (office-reader-epub-lookup-word)
          (should (equal "Intro" asked))
          (set-mark (point))
          (goto-char (+ (point) (length "Intro text")))
          (activate-mark)
          (office-reader-epub-lookup-word)
          (should (equal "Intro text" asked)))
        (goto-char (point-max))
        (deactivate-mark)
        (cl-letf (((symbol-function 'dictionary-search) #'ignore)
                  ((symbol-function 'thing-at-point) (lambda (&rest _) nil)))
          (should-error (office-reader-epub-lookup-word) :type 'user-error))))
    (should (member "ui.lookup-word"
                    (mapcar (lambda (r) (plist-get r :id)) (office-reader-command-map-rows 'epub))))))

(ert-deftest orepp-source-buffer-checks-spelling-of-text-but-not-markup ()
  (orep-test--require-module)
  (skip-unless (office-reader-epub--spell-program))
  (orepp--with-settings
    (orep-test--visiting (orep-test--copy "epub2.epub")
      (office-reader-epub-goto 2)
      (let ((src (office-reader-epub-open-chapter-source)))
        (with-current-buffer src
          (should flyspell-mode)
          (should (eq flyspell-generic-check-word-predicate #'office-reader-epub--spell-predicate))
          (goto-char (point-min))
          (search-forward "<p>Intro")
          (should (office-reader-epub--spell-predicate))
          (goto-char (point-min))
          (search-forward "<div id")
          (should-not (office-reader-epub--spell-predicate))
          (flyspell-mode -1)
          (office-reader-epub-source-toggle-spell-check)
          (should flyspell-mode)
          (office-reader-epub-source-toggle-spell-check)
          (should-not flyspell-mode))
        (let ((office-reader-epub-source-spell-check nil))
          (kill-buffer src)
          (let ((plain (office-reader-epub-open-chapter-source)))
            (with-current-buffer plain (should-not flyspell-mode))))))))

;;;; Highlights and notes

(defmacro orepp--with-annotations (file &rest body)
  "Visit FILE with a fresh annotation directory and settings, then run BODY."
  (declare (indent 1))
  `(let ((office-reader-annotation-directory (make-temp-file "orepp-ann" t)))
     (orepp--with-settings
       (orep-test--visiting ,file ,@body))))

(defun orepp--overlays ()
  "Annotation overlays of the current book buffer, by start."
  (sort (cl-remove-if-not (lambda (o) (overlay-get o 'office-reader-epub-annotation))
                          (overlays-in (point-min) (point-max)))
        (lambda (a b) (< (overlay-start a) (overlay-start b)))))

(defun orepp--select (from to)
  "Select the text from the start of FROM to the end of TO."
  (orep-test--goto-text from)
  (set-mark (point))
  (orep-test--goto-text to)
  (goto-char (+ (point) (length to)))
  (activate-mark))

(ert-deftest orepp-highlight-a-selection-across-elements-draws-saves-and-redraws ()
  (orep-test--require-module)
  (let ((file (orep-test--copy "epub2.epub")))
    (orepp--with-annotations file
      (office-reader-epub-goto 2)
      (orepp--select "Intro text." "Section 1.1")
      (office-reader-annotate-highlight "yellow")
      (deactivate-mark)
      (let* ((overlay (car (orepp--overlays)))
             (record (car (office-reader-annotation-records))))
        (should (= 1 (length (orepp--overlays))))
        (should (equal "Intro text.\nSection 1.1"
                       (replace-regexp-in-string "\n+" "\n"
                                                 (buffer-substring-no-properties
                                                  (overlay-start overlay) (overlay-end overlay)))))
        (should (equal "Intro text. Section 1.1" (plist-get record :quote)))
        (should (string-match-p "\\`cfi=epubcfi(/6/[^,]+,/[^,]+,/[^,]+)\\'" (plist-get record :location)))
        (should (equal (office-reader-annotation-color record)
                       (plist-get (overlay-get overlay 'face) :background)))
        (should (file-exists-p (concat file ".annotations.org")))
        (should (string-match-p "Intro text" (with-temp-buffer
                                               (insert-file-contents (concat file ".annotations.org"))
                                               (buffer-string)))))
      (should-not (buffer-modified-p)))
    (orepp--with-annotations file
      (office-reader-epub-goto 2)
      (should (= 1 (length (orepp--overlays))))
      (let ((overlay (car (orepp--overlays))))
        (should (string-prefix-p "Intro text." (buffer-substring-no-properties
                                                (overlay-start overlay) (overlay-end overlay)))))
      (office-reader-epub-goto 0)
      (should-not (orepp--overlays))
      (office-reader-annotation-goto (car (office-reader-annotation-records)))
      (should (= 2 office-reader-epub--chapter))
      (should (string-prefix-p "Intro text." (buffer-substring-no-properties (point) (+ (point) 11))))
      (office-reader-epub-toggle-paginated)
      (should (= 1 (length (orepp--overlays))))
      (office-reader-annotation-delete (car (office-reader-annotation-records)))
      (should-not (orepp--overlays))
      (should-not (office-reader-annotation-records)))))

(ert-deftest orepp-a-note-without-a-selection-marks-the-point ()
  (orep-test--require-module)
  (let ((file (orep-test--copy "epub2.epub")))
    (orepp--with-annotations file
      (office-reader-epub-goto 2)
      (orep-test--goto-text "Nested")
      (deactivate-mark)
      (office-reader-annotate-note "Check this")
      (let ((overlay (car (orepp--overlays))))
        (should (equal "Check this" (overlay-get overlay 'help-echo)))
        (should (equal "✎" (substring-no-properties (overlay-get overlay 'after-string))))
        (should (= (overlay-start overlay) (overlay-end overlay))))
      (orepp--select "Nested" "section.")
      (office-reader-annotate-note "Range note")
      (should (= 2 (length (orepp--overlays))))
      (should (cl-some (lambda (o) (< (overlay-start o) (overlay-end o))) (orepp--overlays))))))

(ert-deftest orepp-a-selection-over-two-chapters-is-refused ()
  (orep-test--require-module)
  (orepp--with-annotations (orep-test--copy "epub2.epub")
    (office-reader-epub-toggle-paginated)
    (orepp--select "Intro text." "한국어 장입니다.")
    (should-error (office-reader-annotate-highlight "yellow") :type 'user-error)
    (should-not (office-reader-annotation-records))))

(provide 'office-reader-epub-viewing-test)
;;; office-reader-epub-viewing-test.el ends here
