;;; office-reader-epub-views-layout-test.el --- EPUB page layout  -*- lexical-binding: t; -*-

;; Columns, maximum width, justification, hyphenation, custom colours, full
;; screen and the settings menu, each remembered with the book's other view
;; settings.  Uses long.epub; helpers come from office-reader-epub-test.el
;; and office-reader-epub-views-util.el.

(require 'ert)
(require 'cl-lib)
(require 'office-reader-epub)
(require 'office-reader-epub-test)
(require 'office-reader-epub-views-util)

(defun orepv--windows-of-book ()
  "Windows of the selected frame showing the current book, left to right."
  (office-reader-epub--book-windows))

(defmacro orepv--with-single-window (&rest body)
  "Run BODY with the book alone in a frame of 100 columns."
  (declare (indent 0))
  `(progn (delete-other-windows)
          (let ((frame-width-before (frame-width)))
            (ignore frame-width-before)
            ,@body)))

;;;; Columns

(ert-deftest orepv-two-columns-show-the-book-in-two-following-windows ()
  (orep-test--require-module)
  (orepv--with-long-book
    (delete-other-windows)
    (office-reader-epub-columns 2)
    (should (= 2 (length (orepv--windows-of-book))))
    (should follow-mode)
    (office-reader-epub-columns 1)
    (should (= 1 (length (orepv--windows-of-book))))
    (should-not follow-mode)))

(ert-deftest orepv-columns-are-remembered-and-set-up-when-the-book-is-shown ()
  (orep-test--require-module)
  (let ((office-reader-epub-settings-file (make-temp-file "orepv-settings" nil ".eld"))
        (file (orep-test--copy "long.epub")))
    (unwind-protect
        (orep-test--with-places
          (orep-test--visiting file
            (delete-other-windows)
            (office-reader-epub-columns 2))
          (delete-other-windows)
          (orep-test--visiting file
            (office-reader-epub--fit-windows)
            (should (eq 2 office-reader-epub--columns))
            (should (= 2 (length (orepv--windows-of-book))))
            (should follow-mode)))
      (delete-file office-reader-epub-settings-file))))

(ert-deftest orepv-auto-columns-follow-the-room-there-is ()
  (orep-test--require-module)
  (orepv--with-long-book
    (delete-other-windows)
    (office-reader-epub-max-width 20)
    (office-reader-epub-columns 'auto)
    (should (= (min office-reader-epub-max-auto-columns
                    (max 1 (floor (apply #'+ (mapcar #'office-reader-epub--window-room
                                                     (orepv--windows-of-book)))
                                  (+ 20 (* 2 (max 1 left-margin-width))))))
               (length (orepv--windows-of-book))))
    (should (> (length (orepv--windows-of-book)) 1))
    (office-reader-epub-max-width 400)
    (office-reader-epub--fit-windows)
    (should (= 1 (length (orepv--windows-of-book))))))

(ert-deftest orepv-columns-refuse-other-counts ()
  (orep-test--require-module)
  (orepv--with-long-book
    (should-error (office-reader-epub-columns 0) :type 'user-error)
    (should-error (office-reader-epub-columns (1+ (office-reader-epub--max-columns)))
                  :type 'user-error)))

(ert-deftest orepv-toggle-spread-is-two-columns ()
  (orep-test--require-module)
  (orepv--with-long-book
    (delete-other-windows)
    (office-reader-epub-toggle-spread)
    (should (eq 2 office-reader-epub--columns))
    (office-reader-epub-toggle-spread)
    (should (eq 1 office-reader-epub--columns))))

;;;; Maximum width

(ert-deftest orepv-max-width-centres-the-text-with-side-margins ()
  (orep-test--require-module)
  (orepv--with-long-book
    (delete-other-windows)
    (let* ((window (selected-window))
           (room (office-reader-epub--window-room window)))
      (office-reader-epub-max-width 40)
      (should (= (/ (- room 40) 2) (car (window-margins window))))
      (should (= (/ (- room 40) 2) (cdr (window-margins window))))
      (should (= 40 (- (window-body-width window) 0)))
      (office-reader-epub-margin 3)
      (office-reader-epub-max-width 0)
      (should (= 3 (car (window-margins window))))
      (should-not office-reader-epub--max-width))))

(ert-deftest orepv-the-text-is-centred-again-when-the-window-is-resized ()
  (orep-test--require-module)
  (orepv--with-long-book
    (delete-other-windows)
    (let ((other (split-window-right)))
      (office-reader-epub-max-width 30)
      (let ((narrow (car (window-margins))))
        (delete-window other)
        (office-reader-epub--fit-windows)
        (should (> (car (window-margins)) narrow))
        (should (= 30 (window-body-width)))))))

(ert-deftest orepv-the-book-fits-itself-when-its-windows-change ()
  (orep-test--require-module)
  (orepv--with-long-book
    (should (memq #'office-reader-epub--fit-windows window-configuration-change-hook))
    (should (memq #'office-reader-epub--fit-windows window-size-change-functions))))

;;;; Justification

(defun orepv--goto-words (text)
  "Move point to the start of TEXT, wherever the lines of justified text broke it."
  (goto-char (point-min))
  (should (re-search-forward (mapconcat #'regexp-quote (split-string text " ") "[ \n]+") nil t))
  (goto-char (match-beginning 0)))

(defun orepv--chapter-lines ()
  "Lines of the first chapter's text between its heading and the image."
  (split-string (buffer-substring-no-properties (point-min) (point-max)) "\n"))

(ert-deftest orepv-justify-fills-paragraphs-to-the-text-width ()
  (orep-test--require-module)
  (orepv--with-long-book
    (delete-other-windows)
    (office-reader-epub-max-width 60)
    (office-reader-epub-toggle-justify)
    (should office-reader-epub--justify)
    (let* ((width (office-reader-epub--text-width))
           (lines (cl-remove-if-not (lambda (l) (string-match-p "alpha\\|bravo" l)) (orepv--chapter-lines)))
           (full (cl-count-if (lambda (l) (= width (length l))) lines)))
      (should (= 60 width))
      (should (> (length lines) 20))
      ;; Every wrapped line but the last of each of the 40 paragraphs spans the width.
      (should (>= full (* 0.7 (length lines)))))
    (office-reader-epub-toggle-justify)
    (should-not office-reader-epub--justify)
    (should (= 1 (length (cl-remove-if-not (lambda (l) (string-prefix-p "Paragraph 1 of chapter 1" l))
                                           (orepv--chapter-lines)))))))

(ert-deftest orepv-copying-justified-text-gives-the-paragraph-back ()
  (orep-test--require-module)
  (orepv--with-long-book
    (delete-other-windows)
    (office-reader-epub-max-width 40)
    (office-reader-epub-toggle-justify)
    (let ((kill-ring nil))
      (orepv--goto-words "Paragraph 2 of chapter 1")
      (set-mark (point))
      (while (get-text-property (progn (end-of-line) (point)) 'office-reader-epub-wrap)
        (forward-line 1))
      (activate-mark)
      (office-reader-epub-copy)
      (should (string-match-p "\\`Paragraph 2 of chapter 1: [a-z ]+\\.\\'" (car kill-ring)))
      (should-not (string-match-p "[\n]\\|  " (car kill-ring))))))

(ert-deftest orepv-justify-is-remembered-and-keeps-positions-and-annotations ()
  (orep-test--require-module)
  (let ((office-reader-epub-settings-file (make-temp-file "orepv-settings" nil ".eld"))
        (file (orep-test--copy "long.epub"))
        (office-reader-annotation-directory (make-temp-file "orepv-ann" t)))
    (unwind-protect
        (orep-test--with-places
          (orep-test--visiting file
            (delete-other-windows)
            (office-reader-epub-max-width 50)
            (office-reader-epub-toggle-justify)
            (orepv--goto-words "Paragraph 9 of chapter 1")
            (set-mark (point))
            (orepv--goto-words "Paragraph 10 of chapter 1")
            (activate-mark)
            (office-reader-annotate-highlight "yellow")
            (deactivate-mark)
            (should (string-match-p "\\`Paragraph 9 of chapter 1"
                                    (plist-get (car (office-reader-annotation-records)) :quote)))
            (let ((overlay (car (cl-remove-if-not (lambda (o) (overlay-get o 'office-reader-epub-annotation))
                                                  (overlays-in (point-min) (point-max))))))
              (should (string-match-p "\\`Paragraph[ \n]+9[ \n]+of[ \n]+chapter[ \n]+1"
                                      (buffer-substring-no-properties (overlay-start overlay)
                                                                      (overlay-end overlay))))))
          (orep-test--visiting file
            (should office-reader-epub--justify)
            (should (= 50 office-reader-epub--max-width))))
      (delete-file office-reader-epub-settings-file))))

;;;; Hyphenation

(ert-deftest orepv-hyphenation-keeps-the-soft-hyphens-of-the-book ()
  (orep-test--require-module)
  (orepv--with-long-book
    (should-not (string-search "­" (buffer-string)))
    (should (string-search "extraordinary" (buffer-string)))
    (office-reader-epub-toggle-hyphenation)
    (should office-reader-epub--hyphenate)
    (should (string-search "extra­ordinary" (buffer-string)))
    (should-not (string-search "" (buffer-string)))
    (office-reader-epub-toggle-hyphenation)
    (should-not (string-search "­" (buffer-string)))))

;;;; Colours, full screen, reload, menu

(ert-deftest orepv-custom-colors-join-the-themes-and-are-remembered ()
  (orep-test--require-module)
  (let ((office-reader-epub-settings-file (make-temp-file "orepv-settings" nil ".eld"))
        (file (orep-test--copy "long.epub")))
    (unwind-protect
        (orep-test--with-places
          (orep-test--visiting file
            (office-reader-epub-theme-colors "#102030" "#e0d0c0")
            (should (eq 'custom office-reader-epub--theme))
            (should (equal "#102030" (plist-get (car (alist-get 'default face-remapping-alist)) :background)))
            (office-reader-epub-theme 'light)
            (should (eq 'custom (office-reader-epub-theme 'custom))))
          (orep-test--visiting file
            (should (equal '(:background "#102030" :foreground "#e0d0c0") office-reader-epub--colors))
            (should (eq 'custom office-reader-epub--theme))
            (should (eq 'light (office-reader-epub-theme)))))
      (delete-file office-reader-epub-settings-file))))

(ert-deftest orepv-fullscreen-toggles-the-frame-parameter ()
  (let (seen)
    (cl-letf (((symbol-function 'frame-parameter) (lambda (_f p) (and (eq p 'fullscreen) (car seen))))
              ((symbol-function 'set-frame-parameter) (lambda (_f p v) (push v seen))))
      (office-reader-epub-fullscreen)
      (should (eq 'fullboth (car seen)))
      (office-reader-epub-fullscreen)
      (should (null (car seen))))))

(ert-deftest orepv-the-settings-menu-runs-the-chosen-setting ()
  (orep-test--require-module)
  (orepv--with-long-book
    (cl-letf (((symbol-function 'completing-read)
               (lambda (&rest _) "Hyphenation")))
      (office-reader-epub-view-settings))
    (should office-reader-epub--hyphenate)))

(ert-deftest orepv-reload-reads-the-book-again-keeping-the-settings ()
  (orep-test--require-module)
  (orepv--with-long-book
    (office-reader-epub-toggle-hyphenation)
    (office-reader-epub-goto 1)
    (office-reader-epub-reload)
    (should office-reader-epub--hyphenate)
    (should (string-search "extra\u00adordinary" (buffer-string)))))

(provide 'office-reader-epub-views-layout-test)
;;; office-reader-epub-views-layout-test.el ends here
