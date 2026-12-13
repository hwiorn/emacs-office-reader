;;; office-reader-epub-views-annotations-test.el --- EPUB annotation styles and export  -*- lexical-binding: t; -*-

;; Underline, squiggly and strikethrough annotations kept in the sidecar,
;; drawn as overlays, and the Markdown/Org export of a book's annotations.
;; Helpers come from office-reader-epub-test.el and
;; office-reader-epub-viewing-test.el.

(require 'ert)
(require 'cl-lib)
(require 'office-reader-epub)
(require 'office-reader-epub-test)
(require 'office-reader-epub-views-util)
(require 'office-reader-epub-viewing-test)

(ert-deftest orepv-annotation-styles-are-stored-and-drawn ()
  (orep-test--require-module)
  (let ((file (orep-test--copy "epub2.epub")))
    (orepp--with-annotations file
      (office-reader-epub-goto 2)
      (orepp--select "Intro text." "Section 1.1")
      (office-reader-epub-annotate-underline "green")
      (orepp--select "Nested" "section.")
      (office-reader-epub-annotate-squiggly "pink")
      (orep-test--goto-text "Section 1.1")
      (orepp--select "Section 1.1" "Section 1.1")
      (office-reader-epub-annotate-strikethrough "blue")
      (deactivate-mark)
      (should (equal '("underline" "squiggly" "strikethrough")
                     (mapcar (lambda (r) (plist-get r :style))
                             (office-reader-annotation-records))))
      (let ((faces (mapcar (lambda (o) (overlay-get o 'face)) (orepp--overlays))))
        (should (= 3 (length faces)))
        (should (cl-some (lambda (f) (eq 'line (plist-get (plist-get f :underline) :style))) faces))
        (should (cl-some (lambda (f) (eq 'wave (plist-get (plist-get f :underline) :style))) faces))
        (should (cl-some (lambda (f) (equal "#5ac8fa" (plist-get f :strike-through))) faces))
        (should-not (cl-some (lambda (f) (plist-get f :background)) faces)))
      (should (string-match-p ":OR_STYLE: squiggly"
                              (with-temp-buffer
                                (insert-file-contents (concat file ".annotations.org"))
                                (buffer-string)))))
    ;; A new visit reads the styles back from the sidecar.
    (orepp--with-annotations file
      (office-reader-epub-goto 2)
      (should (equal '(underline squiggly strikethrough)
                     (mapcar #'office-reader-annotation-style (office-reader-annotation-records)))))))

(ert-deftest orepv-a-highlight-stays-a-background-colour ()
  (orep-test--require-module)
  (orepp--with-annotations (orep-test--copy "epub2.epub")
    (office-reader-epub-goto 2)
    (orepp--select "Intro text." "Intro text.")
    (office-reader-annotate-highlight "yellow")
    (should (eq 'highlight (office-reader-annotation-style (car (office-reader-annotation-records)))))
    (should (equal "#ffd400" (plist-get (overlay-get (car (orepp--overlays)) 'face) :background)))))

(ert-deftest orepv-old-sidecars-without-a-style-column-still-read ()
  (let* ((file (make-temp-file "orepv" nil ".annotations.tsv"))
         (sc (progn
               (with-temp-file file
                 (insert "id\tkind\tlocation\tquote\tcolor\tnote\tauthor\tcreated\tmodified\n"
                         "a1\thighlight\tcfi=x\tquoted\tyellow\t\tme\t2026\t\n"))
               (office-reader-annotation-read file))))
    (unwind-protect
        (let ((record (car (office-reader-annotation-sidecar-records sc))))
          (should (equal "quoted" (plist-get record :quote)))
          (should (eq 'highlight (office-reader-annotation-style record))))
      (delete-file file))))

(ert-deftest orepv-export-writes-markdown-in-book-order-under-chapter-names ()
  (orep-test--require-module)
  (let ((file (orep-test--copy "epub2.epub"))
        (out (make-temp-file "orepv-export" nil ".md")))
    (orepp--with-annotations file
      (office-reader-epub-toggle-paginated)
      (orepp--select "Nested" "section.")
      (office-reader-annotate-note "later note")
      (orepp--select "Intro text." "Intro text.")
      (office-reader-epub-annotate-underline "green")
      (office-reader-epub-export-annotations out)
      (let ((text (with-temp-buffer (insert-file-contents out) (buffer-string))))
        (should (string-prefix-p (format "# %s\n" (office-reader-epub--book-title)) text))
        (should (string-match "^## .+\n\n> Intro text\\." text))
        (should (< (string-match "> Intro text\\." text) (string-match "> Nested" text)))
        (should (string-match-p "- Style: underline, colour: green" text))
        (should (string-match-p "- Note: later note" text))))
    (delete-file out)))

(ert-deftest orepv-export-writes-org-when-the-file-is-org ()
  (orep-test--require-module)
  (let ((file (orep-test--copy "epub2.epub"))
        (out (make-temp-file "orepv-export" nil ".org")))
    (orepp--with-annotations file
      (office-reader-epub-goto 2)
      (orepp--select "Intro text." "Intro text.")
      (office-reader-epub-annotate-squiggly "pink")
      (office-reader-epub-export-annotations out)
      (let ((text (with-temp-buffer (insert-file-contents out) (buffer-string))))
        (should (string-match-p "^#\\+TITLE: " text))
        (should (string-match-p "^\\* .+\n#\\+BEGIN_QUOTE\nIntro text\\.\n#\\+END_QUOTE" text))
        (should (string-match-p "- Style :: squiggly (pink)" text))))
    (delete-file out)))

(ert-deftest orepv-export-without-annotations-is-refused ()
  (orep-test--require-module)
  (orepp--with-annotations (orep-test--copy "epub2.epub")
    (should-error (office-reader-epub-export-annotations (make-temp-file "orepv")) :type 'user-error)))

(provide 'office-reader-epub-views-annotations-test)
;;; office-reader-epub-views-annotations-test.el ends here
