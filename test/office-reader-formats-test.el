;;; office-reader-formats-test.el --- Tests for the save format registry -*- lexical-binding: t; -*-

;;; Commentary:

;; Pure helpers need no module.  One test per registry entry writes a fixture
;; of its format through the entry and opens the result again with the module
;; that reads it (or checks the magic bytes of images and the markers of text
;; formats).  Tests skip a format whose module is not built, unless
;; OFFICE_READER_REQUIRE_MODULES lists it.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'office-reader)
(require 'office-reader-formats)
(require 'office-reader-verify-util)

(defvar orft--modules-loaded nil)

(defun orft--use (&rest formats)
  "Load every module in FORMATS, or skip the calling test."
  (dolist (f formats) (orv-require f)))

(defun orft--temp ()
  "A new temporary directory."
  (file-name-as-directory (make-temp-file "orft" t)))

(defun orft--bytes (file &optional n)
  "The first N (default all) bytes of FILE as a unibyte string."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (let ((coding-system-for-read 'no-conversion))
      (insert-file-contents-literally file nil 0 n))
    (buffer-string)))

(defun orft--text (file)
  "FILE decoded as UTF-8."
  (with-temp-buffer
    (insert-file-contents file)
    (buffer-string)))

;;;; Pure helpers

(ert-deftest orft-parse-pages ()
  (should (equal (office-reader-formats-parse-pages "" 4) '(1 2 3 4)))
  (should (equal (office-reader-formats-parse-pages "  " 3) '(1 2 3)))
  (should (equal (office-reader-formats-parse-pages "2-3,1" 5) '(1 2 3)))
  (should (equal (office-reader-formats-parse-pages "4-" 6) '(4 5 6)))
  (should (equal (office-reader-formats-parse-pages "-2" 6) '(1 2)))
  (should (equal (office-reader-formats-parse-pages "3, 3,1-2" 6) '(1 2 3)))
  (should-error (office-reader-formats-parse-pages "0" 4) :type 'user-error)
  (should-error (office-reader-formats-parse-pages "5" 4) :type 'user-error)
  (should-error (office-reader-formats-parse-pages "3-2" 4) :type 'user-error)
  (should-error (office-reader-formats-parse-pages "a" 4) :type 'user-error)
  (should-error (office-reader-formats-parse-pages "-" 4) :type 'user-error))

(ert-deftest orft-pages-spec-inverts-parse ()
  (should (equal (office-reader-formats--pages-spec '(1 2 3 5 7 8)) "1-3,5,7-8"))
  (should (equal (office-reader-formats-parse-pages
                  (office-reader-formats--pages-spec '(2 4 5 6)) 9)
                 '(2 4 5 6))))

(ert-deftest orft-encode-bom-and-eol ()
  (should (equal (office-reader-formats-encode "a\nb" 'utf-8 'crlf) "a\r\nb"))
  (should (equal (office-reader-formats-encode "a\r\nb" 'utf-8 'lf) "a\nb"))
  (should (equal (office-reader-formats-encode "é" 'utf-8-with-signature 'lf)
                 "\357\273\277\303\251"))
  (should (equal (office-reader-formats-encode "A" 'utf-16le-with-signature 'lf)
                 "\377\376A\0"))
  (should (equal (office-reader-formats-encode "가" 'korean-cp949 'lf) "\260\241"))
  (should (equal (office-reader-formats-encode "가" 'euc-kr 'lf) "\260\241")))

(ert-deftest orft-encode-refuses-unencodable ()
  (let ((err (should-error (office-reader-formats-encode "a가" 'iso-8859-1 'lf)
                           :type 'user-error)))
    (should (string-match-p "U\\+AC00" (cadr err)))))

(ert-deftest orft-numbered-names ()
  (should (equal (office-reader-formats--numbered "/x/a.png" 3) "/x/a-3.png"))
  (should (equal (office-reader-formats--numbered "/x/a.b.png" 12) "/x/a.b-12.png")))

(ert-deftest orft-registry-ids-unique-and-complete ()
  (let ((ids (mapcar #'office-reader-save-format-id office-reader-save-formats)))
    (should (= (length ids) (length (delete-dups (copy-sequence ids)))))
    (dolist (e office-reader-save-formats)
      (should (consp (office-reader-save-format-label e)))
      (should (stringp (car (office-reader-save-format-label e))))
      (should (stringp (cdr (office-reader-save-format-label e))))
      (should (office-reader-save-format-extensions e))
      (should (functionp (office-reader-save-format-writer e)))
      (should (memq (office-reader-save-format-kind e) '(save export)))
      (should (memq (office-reader-save-format-output e) '(file numbered))))
    (dolist (fmt '(hwp pdf epub grid deck word))
      (should (office-reader-save-formats-for fmt 'save)))))

(ert-deftest orft-label-follows-language ()
  (let ((entry (office-reader-save-format-get 'word-docx)))
    (let ((office-reader-formats-language 'ko))
      (should (equal (office-reader-save-format-name entry) "Word 문서")))
    (let ((office-reader-formats-language 'en))
      (should (equal (office-reader-save-format-name entry) "Word document")))))

;;;; Every entry writes and reopens

(defconst orft--fixture
  '((hwp . "hwp/multipage3.hwpx") (pdf . "pdf/multipage4.pdf") (word . "word/sample.docx")
    (grid . "grid/multisheet.xlsx") (deck . "deck/sample.pptx") (epub . "epub/epub3-ko.epub")
    (comic . "comic/sample.cbr") (photo . "photo/small.psd")
    (djvu . "djvu/in-flanders-fields-1921.djvu")
    (audio . "audio/sample.scraft")))

(defconst orft--options
  '((pdf-pages :pages "2-3")
    (pdf-encrypted :open-password "pw")
    (pdf-png :pages "1-2" :dpi 72)
    (pdf-jpeg :pages "1" :dpi 72)
    (pdf-tiff :pages "1" :dpi 72)
    (pdf-text :pages "1-2")
    (deck-png :slides "1-2" :scale 1.0)
    (deck-jpeg :slides "2" :scale 1.0)
    (deck-pdf :slides "1-2")
    (deck-gif :seconds 1.0)
    (word-png :pages "1-2")
    (word-pdf :pages "1-2")
    (djvu-png :pages "1-2" :dpi 20)
    (grid-pdf :sheets all))
  "Options a test gives an entry whose defaults write everything or nothing useful.")

(defconst orft--counts
  '((pdf-pages . 2) (pdf-png . 2) (pdf-jpeg . 1) (pdf-tiff . 1) (deck-png . 2) (deck-jpeg . 1)
    (word-png . 2) (comic-images . 5) (djvu-png . 2))
  "Files an entry writes, or pages of the PDF it writes, for `orft--options'.")

(defun orft--pdf-pages (file &optional password)
  "Pages of the PDF at FILE."
  (orv-require 'pdf)
  (office-reader-pdf-dyn-page-count
   (if password (office-reader-pdf-dyn-open-with-password file password)
     (office-reader-pdf-dyn-open file))))

(defun orft--check (entry file options)
  "Open FILE, written by ENTRY with OPTIONS, with the module that reads it."
  (let ((ext (downcase (file-name-extension file)))
        (fmt (office-reader-save-format-format entry))
        (id (office-reader-save-format-id entry)))
    (should (file-exists-p file))
    (should (> (file-attribute-size (file-attributes file)) 0))
    (when (and (eq fmt 'photo) (not (equal ext "pdf")))
      (orv-require 'photo)
      (should (equal (office-reader-photo-dyn-size (office-reader-photo-dyn-open file)) '(64 . 48))))
    (pcase ext
      ("png" (should (equal (substring (orft--bytes file 8) 1 4) "PNG")))
      ((or "jpg" "jpeg") (should (equal (orft--bytes file 2) "\377\330")))
      ((or "tif" "tiff") (should (member (orft--bytes file 4) '("II*\0" "MM\0*"))))
      ("gif" (should (equal (orft--bytes file 6) "GIF89a")))
      ("pdf"
       (let ((pages (orft--pdf-pages file (plist-get options :open-password)))
             (want (cdr (assq id orft--counts))))
         (should (> pages 0))
         (when want (should (= pages want)))
         (when (eq id 'deck-pdf) (should (= pages 2)))
         (when (eq id 'word-pdf) (should (= pages 2)))))
      ((or "hwp" "hwpx")
       (orv-require 'hwp)
       (should (> (office-reader-hwp-dyn-page-count (office-reader-hwp-dyn-open file nil)) 0)))
      ((or "xlsx" "xlsm" "xltx" "xltm" "json")
       (orv-require 'grid)
       (should (> (length (office-reader-grid-dyn-sheets (office-reader-grid-dyn-open file))) 0)))
      ("ods"
       (orv-require 'grid)
       (should (equal (orft--bytes file 4) "PK\3\4"))
       (should (equal (substring (orft--bytes file 84) 30) "mimetypeapplication/vnd.oasis.opendocument.spreadsheet"))
       (should (> (length (office-reader-grid-dyn-sheets (office-reader-grid-dyn-open file))) 0)))
      ("odp"
       (should (equal (orft--bytes file 4) "PK\3\4"))
       (should (equal (substring (orft--bytes file 85) 30) "mimetypeapplication/vnd.oasis.opendocument.presentation")))
      ((or "pptx" "ppsx" "potx" "deckcraft")
       (orv-require 'deck)
       (should (> (office-reader-deck-dyn-slide-count (office-reader-deck-dyn-open file)) 0)))
      ((or "cbz" "cb7" "cbt")
       (orv-require 'comic)
       (let ((doc (office-reader-comic-dyn-open file nil)))
         (should (= (office-reader-comic-dyn-page-count doc) 5))
         (should (equal (office-reader-comic-dyn-page-name doc 3) "page10.png"))))
      ("epub"
       (orv-require 'epub)
       (should (equal (plist-get (office-reader-epub-dyn-metadata (office-reader-epub-dyn-open file))
                                 :version)
                      "3.0")))
      ((or "scraft" "wav" "flac" "aiff" "mp3" "raw" "ogg" "opus" "m4a" "caf")
       (orv-require 'audio)
       (should (> (file-attribute-size (file-attributes file)) 0))
       (unless (member ext '("raw" "ogg" "opus" "m4a" "caf"))
         (should (> (office-reader-audio-dyn-duration (office-reader-audio-dyn-open file)) 0.0))))
      (_
       (cond
        ((and (eq fmt 'grid) (equal ext "html"))
         (orv-require 'grid)
         (should (> (length (office-reader-grid-dyn-sheets (office-reader-grid-dyn-open file))) 0)))
        ((and (eq fmt 'word) (member ext '("docm" "dotx" "dotm" "docx" "odt" "ott" "fodt" "rtf"
                                           "html" "md" "txt" "tex" "xml")))
         (orv-require 'word)
         (should (> (office-reader-word-dyn-page-count (office-reader-word-dyn-open file)) 0)))
        ((member ext '("docx"))
         (orv-require 'word)
         (should (> (office-reader-word-dyn-page-count (office-reader-word-dyn-open file)) 0)))
        ((equal ext "rtf") (should (string-prefix-p "{\\rtf" (orft--text file))))
        ((equal ext "html") (should (string-match-p "<html\\|<!DOCTYPE" (orft--text file))))
        ((equal ext "xfdf") (should (string-match-p "xfdf" (orft--text file))))
        (t (should (> (length (string-trim (orft--text file))) 0))))))))

(defun orft--write-and-check (id)
  "Write the fixture of ID's format through ID and check every file written."
  (let* ((entry (office-reader-save-format-get id))
         (fmt (office-reader-save-format-format entry)))
    (when (and (eq fmt 'audio)
               (memq id '(audio-ogg audio-opus audio-m4a audio-caf))
               (not (executable-find "ffmpeg")))
      (ert-skip "ffmpeg not installed"))
    (when (and (member "org" (office-reader-save-format-extensions entry))
               (not (or (featurep 'office-reader-weavon-dyn)
                        (office-reader-module-path 'weavon)
                        (executable-find "weavon"))))
      (ert-skip "office-reader-weavon-dyn not built"))
    (orft--use fmt)
    (let* ((src (orv-copy fmt (cdr (assq fmt orft--fixture))))
           (before (orft--bytes src))
           (dir (orft--temp))
           (options (cdr (assq id orft--options)))
           (target (expand-file-name
                    (concat "out." (car (office-reader-save-format-extensions entry))) dir)))
      (orv-visiting src
        (let* ((modified (buffer-modified-p))
               (files (office-reader-formats-save id target options))
               (want (cdr (assq id orft--counts))))
          (should files)
          (if (eq (office-reader-save-format-output entry) 'numbered)
              (should (= (length files) (or want 1)))
            (should (equal files (list target))))
          (dolist (f files) (orft--check entry f options))
          (if (office-reader-save-format-visits entry)
              (progn (should (equal buffer-file-name target))
                     (should-not (buffer-modified-p)))
            (should (equal buffer-file-name src))
            (should (eq (buffer-modified-p) modified))
            (should (equal (orft--bytes src) before))))))))

(dolist (entry office-reader-save-formats)
  (let ((id (office-reader-save-format-id entry)))
    (eval `(ert-deftest ,(intern (format "orft-writes-and-reopens-%s" id)) ()
             (orft--write-and-check ',id))
          t)))

;;;; Behaviour around the writers

(ert-deftest orft-copies-carry-unsaved-edits-and-keep-the-flag ()
  (orft--use 'word)
  (let* ((src (orv-copy 'word))
         (out (concat (orft--temp) "copy.txt")))
    (orv-visiting src
      (office-reader-word-dyn-insert-text office-reader--doc "zebra-marker ")
      (should (office-reader-word-dyn-modified-p office-reader--doc))
      (office-reader-formats-save 'word-text out)
      (should (string-match-p "zebra-marker" (orft--text out)))
      (should (office-reader-word-dyn-modified-p office-reader--doc)))))

(ert-deftest orft-deck-export-does-not-reset-the-modified-flag ()
  (orft--use 'deck)
  (let ((src (orv-copy 'deck)))
    (orv-visiting src
      (office-reader-deck-dyn-set-notes office-reader--doc 0 "edited")
      (office-reader-formats-save 'deck-pdf (concat (orft--temp) "d.pdf") '(:slides "1"))
      (office-reader-formats-save 'deck-ppsx (concat (orft--temp) "d.ppsx"))
      (should (office-reader-deck-dyn-modified-p office-reader--doc)))))

(ert-deftest orft-pdf-variants-hold-what-they-say ()
  (orft--use 'pdf)
  (let ((src (orv-copy 'pdf)) (dir (orft--temp)))
    (orv-visiting src
      (let ((a (concat dir "a.pdf")) (e (concat dir "e.pdf")) (o (concat dir "o14.pdf")))
        (office-reader-formats-save 'pdf-a2b a)
        (should (string-match-p "\"compliant\":true"
                                (office-reader-pdf-dyn-execute (office-reader-pdf-dyn-open a)
                                                               "pdfa_verify" "{\"level\":\"2b\"}")))
        (office-reader-formats-save 'pdf-encrypted e '(:open-password "pw" :printing low))
        (should-error (office-reader-pdf-dyn-open e))
        (should (= (office-reader-pdf-dyn-page-count
                    (office-reader-pdf-dyn-open-with-password e "pw"))
                   4))
        (office-reader-formats-save 'pdf-optimized o '(:version "1.4"))
        (should (string-prefix-p "%PDF-1.4" (orft--bytes o 8)))
        (should-error (office-reader-formats-save 'pdf-encrypted (concat dir "x.pdf"))
                      :type 'user-error)
        (should-error (office-reader-formats-save 'pdf-pages (concat dir "y.pdf"))
                      :type 'user-error)))))

(ert-deftest orft-pdf-image-page-numbers-follow-the-pages-asked-for ()
  (orft--use 'pdf)
  (let ((src (orv-copy 'pdf)) (dir (orft--temp)))
    (orv-visiting src
      (should (equal (mapcar #'file-name-nondirectory
                             (office-reader-formats-save 'pdf-png (concat dir "pg.png")
                                                         '(:pages "2,4" :dpi 50)))
                     '("pg-2.png" "pg-4.png"))))))

(ert-deftest orft-word-xml-flavours-differ ()
  (orft--use 'word)
  (let ((src (orv-copy 'word)) (dir (orft--temp)))
    (orv-visiting src
      (office-reader-formats-save 'word-xml (concat dir "flat.xml"))
      (office-reader-formats-save 'word-wordml2003 (concat dir "w2003.xml"))
      (should (string-match-p "pkg:package" (orft--text (concat dir "flat.xml"))))
      (should (string-match-p "w:wordDocument" (orft--text (concat dir "w2003.xml")))))))

(ert-deftest orft-ooxml-flavours-have-their-own-content-type ()
  (orft--use 'word 'grid 'deck)
  (cl-flet ((ctype (file)
              (with-temp-buffer
                (call-process "unzip" nil t nil "-p" file "\\[Content_Types\\].xml")
                (buffer-string))))
    (let ((dir (orft--temp)))
      (orv-visiting (orv-copy 'word)
        (office-reader-formats-save 'word-dotx (concat dir "t.dotx"))
        (office-reader-formats-save 'word-docm (concat dir "m.docm"))
        (should (string-match-p "wordprocessingml.template.main" (ctype (concat dir "t.dotx"))))
        (should (string-match-p "ms-word.document.macroEnabled.main" (ctype (concat dir "m.docm")))))
      (orv-visiting (orv-copy 'grid)
        (office-reader-formats-save 'grid-xlsm (concat dir "m.xlsm"))
        (office-reader-formats-save 'grid-xltx (concat dir "t.xltx"))
        (should (string-match-p "macroEnabled.main" (ctype (concat dir "m.xlsm"))))
        (should (string-match-p "spreadsheetml.template.main" (ctype (concat dir "t.xltx")))))
      (orv-visiting (orv-copy 'deck)
        (office-reader-formats-save 'deck-ppsx (concat dir "s.ppsx"))
        (office-reader-formats-save 'deck-potx (concat dir "t.potx"))
        (should (string-match-p "presentationml.slideshow.main" (ctype (concat dir "s.ppsx"))))
        (should (string-match-p "presentationml.template.main" (ctype (concat dir "t.potx"))))))))

(ert-deftest orft-epub-keeps-the-book-version ()
  (orft--use 'epub)
  (let ((dir (orft--temp)))
    (orv-visiting (orv-copy 'epub "epub/epub2.epub")
      (let ((out (concat dir "two.epub")))
        (office-reader-formats-save 'epub-save out)
        (should (equal (plist-get (office-reader-epub-dyn-metadata (office-reader-epub-dyn-open out))
                                  :version)
                       "2.0"))))))

(ert-deftest orft-epub-text-has-every-chapter ()
  (orft--use 'epub)
  (orv-visiting (orv-copy 'epub)
    (let ((text (office-reader-formats-epub-text)))
      (should (> (length text) 20))
      (should (string-match-p "\n\n" text)))))

(ert-deftest orft-hwp-text-honours-encoding ()
  (orft--use 'hwp)
  (let ((dir (orft--temp)))
    (orv-visiting (orv-copy 'hwp)
      (office-reader-formats-save 'hwp-text (concat dir "u.txt"))
      (office-reader-formats-save 'hwp-text (concat dir "k.txt") '(:encoding korean-cp949))
      (let ((utf (orft--text (concat dir "u.txt"))))
        (should (> (length utf) 0))
        (should (equal (with-temp-buffer
                         (let ((coding-system-for-read 'korean-cp949))
                           (insert-file-contents (concat dir "k.txt")))
                         (buffer-string))
                       utf))))))

(ert-deftest orft-refuses-other-formats-and-missing-folder ()
  (orft--use 'word)
  (orv-visiting (orv-copy 'word)
    (should-error (office-reader-formats-save 'pdf-copy (concat (orft--temp) "x.pdf"))
                  :type 'user-error)
    (should-error (office-reader-formats-save 'word-text "/nonexistent-folder/x.txt")
                  :type 'user-error)))

(ert-deftest orft-save-as-asks-and-names-the-file ()
  (orft--use 'pdf)
  (let* ((dir (orft--temp))
         (src (orv-copy 'pdf))
         (asked nil)
         (cands nil))
    (orv-visiting src
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (prompt coll &rest _)
                   (push prompt asked)
                   (let ((c (if (functionp coll) (funcall coll "" nil t) coll)))
                     (setq cands (mapcar (lambda (x) (if (consp x) (car x) x)) c))
                     (cl-find-if (lambda (x) (string-match-p "PNG" x)) cands))))
                ((symbol-function 'read-number) (lambda (&rest _) 50))
                ((symbol-function 'read-string) (lambda (&rest _) "1"))
                ((symbol-function 'read-file-name) (lambda (&rest _) (concat dir "shot"))))
        (let ((files (progn (call-interactively #'office-reader-export)
                            (directory-files dir t "\\.png\\'"))))
          (should (equal (mapcar #'file-name-nondirectory files) '("shot-1.png")))))
      (should (cl-find-if (lambda (c) (string-match-p "TIFF" c)) cands))
      (should-not (cl-find-if (lambda (c) (string-match-p "HWP" c)) cands)))))

(provide 'office-reader-formats-test)
;;; office-reader-formats-test.el ends here
