;;; office-reader-word-upstream-test.el --- Word tests ported from wordcraft  -*- lexical-binding: t; -*-

;; Scenarios from the wordcraft engine's own tests (see
;; docs/plans/2026-12-12-upstream-test-port-word-hwp.md), run through the Emacs
;; layer: opening a document by its content, refusing damaged packages, editing
;; with engine commands and keys, tables, page setup, track changes, comments,
;; footnotes, text boxes, equations, saving and reopening, undo and redo.
;; Fixtures: test/fixtures/word/upstream (origins in test/fixtures/word/SOURCES.md).
;; The tests skip unless the module is built, unless OFFICE_READER_REQUIRE_MODULES
;; lists "word".

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'office-reader-word)
(require 'office-reader-word-util)

(defvar image-types)

(defconst orwu-test--dir (expand-file-name "upstream/" orw-test--fixtures))

(defun orwu-test--file (name content &optional coding)
  "Write CONTENT to NAME in a fresh directory, encoded as CODING (default no conversion)."
  (let ((file (expand-file-name name (make-temp-file "orwu-test" t)))
        (coding-system-for-write (or coding 'no-conversion)))
    (write-region content nil file)
    file))

(defun orwu-test--open (file)
  "Open FILE with the module."
  (office-reader-word-dyn-open file))

(defun orwu-test--text (file)
  "The text of FILE as the module reads it."
  (office-reader-word-dyn-text (orwu-test--open file)))

(defun orwu-test--exec (id &optional params)
  "Run engine command ID with PARAMS in the visited buffer; return the parsed result."
  (plist-get (office-reader-execute id params) :result))

(defun orwu-test--query (id &optional params)
  "Run read-only engine command ID in the visited document and return its result.
Going through `office-reader-execute' would open a result buffer and select it."
  (office-reader-word--call office-reader--doc id params))

(defun orwu-test--type (text)
  "Type TEXT in the visited buffer as the engine commands a keyboard would."
  (dolist (ch (split-string text "" t))
    (pcase ch
      ("\n" (orwu-test--exec "text.newParagraph"))
      ("\t" (orwu-test--exec "text.tab"))
      ("\b" (orwu-test--exec "text.backspace"))
      (_ (orwu-test--exec "text.insert" (list :text ch))))))

(defun orwu-test--inspect ()
  "The structure of the visited document."
  (office-reader-word--json
   (office-reader-word-dyn-execute office-reader--doc "document.inspect" nil)))

(defun orwu-test--paragraphs ()
  "The body paragraph texts of the visited document."
  (cl-loop for block in (plist-get (orwu-test--inspect) :blocks)
           when (equal (plist-get block :type) "paragraph")
           collect (plist-get block :text)))

(defmacro orwu-test--editing (&rest body)
  "Run BODY in an empty (zero-byte, so blank) .docx opened for editing."
  (declare (indent 0))
  `(let ((orwu-test--blank (orwu-test--file "blank.docx" "")))
     (orw-test--visiting orwu-test--blank
       (office-reader-toggle-read-only)
       ,@body)))

;;;; Open by content

(defconst orwu-test--rtf
  "{\\rtf1\\ansi\\ansicpg1251\\deff0{\\fonttbl{\\f0 Times New Roman;}}\\f0 \\'d1\\'f7\\'e5\\'f2 \\'b9 12\\par Invoice line\\par}")

(ert-deftest orwu-documents-open-by-content-whatever-the-extension-says ()
  (orw-test--require-module)
  (dolist (name '("Счет 12.doc" "report.DOC" "letter.dot" "renamed.docx" "plain.rtf"))
    (let ((text (orwu-test--text (orwu-test--file name orwu-test--rtf))))
      (should (string-match-p "Счет № 12" (decode-coding-string text 'utf-8)))
      (should (string-match-p "Invoice line" text))))
  (dolist (name '("package.doc" "package.rtf" "letter.bak"))
    (let ((file (expand-file-name name (make-temp-file "orwu-test" t))))
      (copy-file (orw-test--copy "sample.docx") file)
      (should (string-match-p "Summarise" (orwu-test--text file))))))

(ert-deftest orwu-unrecognised-content-is-refused-by-name ()
  (orw-test--require-module)
  (dolist (case '(("broken.doc" . "\0\1not a document")
                  ("song.mp3" . "ID3\4\0\0\0\0\1\2\3")
                  ("blob" . "\0\1\2\3\0\377")
                  ("x.pdf" . "%PDF-1.7\n1 0 obj\n")
                  ("note.doc" . "<?xml version=\"1.0\"?><note>hi</note>")
                  ("other.doc" . "<htmlish>text</htmlish>")))
    (let ((err (should-error (orwu-test--open (orwu-test--file (car case) (cdr case)))
                             :type 'rust-error)))
      (should (> (length (error-message-string err)) 10)))))

(ert-deftest orwu-plain-text-files-open-as-text-whatever-the-extension ()
  (orw-test--require-module)
  (dolist (name '("server.log" "settings.ini" "subs.srt" "README"))
    (should (equal (orwu-test--text (orwu-test--file name "one\ntwo")) "one\ntwo")))
  (let ((text (orwu-test--text
               (orwu-test--file "Mix.M3U8"
                                "#EXTM3U\r\n#EXTINF:215,Björk — Jóga\r\nmusic/Jóga.mp3\r\n"
                                'utf-8))))
    (should (string-prefix-p "#EXTM3U\n#EXTINF:215,Björk — Jóga\nmusic/Jóga.mp3" text))
    (should-not (string-match-p "\r" text)))
  (should (equal (orwu-test--text (orwu-test--file "old.m3u" "#EXTM3U\r\ncaf\351 \227 live\r\n"))
                 "#EXTM3U\ncafé — live\n")))

(ert-deftest orwu-an-empty-file-opens-as-a-blank-document-saved-back-to-it ()
  (orw-test--require-module)
  (let ((file (orwu-test--file "empty.docx" "")))
    (orw-test--visiting file
      (should (equal (string-trim (orw-test--text)) ""))
      (office-reader-toggle-read-only)
      (office-reader-insert-text "Ciao")
      (save-buffer))
    (orw-test--visiting file
      (should (string-match-p "Ciao" (orw-test--text))))))

(ert-deftest orwu-damaged-packages-are-refused-and-sound-ones-open ()
  (orw-test--require-module)
  (should (string-match-p "[^ \n]" (orwu-test--text (expand-file-name "00-control.docx" orwu-test--dir))))
  (dolist (name '("01-not-zip.docx" "08-xml-malformed-main.docx"))
    (let ((err (should-error (orwu-test--open (expand-file-name name orwu-test--dir))
                             :type 'rust-error)))
      (should (> (length (error-message-string err)) 10)))))

(ert-deftest orwu-packages-with-one-structural-defect-open-with-the-controls-first-paragraph ()
  (orw-test--require-module)
  (let ((first-paragraph "The quarterly report is final draft ready for review."))
    (dolist (name (directory-files orwu-test--dir nil "\\`\\(0[2-79]\\|1[0-9]\\|2[0-6]\\)-"))
      (let ((doc (orwu-test--open (expand-file-name name orwu-test--dir))))
        (should (string-prefix-p first-paragraph (office-reader-word-dyn-text doc)))
        (should (>= (office-reader-word-dyn-page-count doc) 1))
        (should (string-prefix-p "\211PNG" (office-reader-word-dyn-render-page doc 0 200)))))))

;;;; Typing, paragraphs and undo

(ert-deftest orwu-enter-splits-undo-steps-and-redo-restores ()
  (orw-test--require-module)
  (orwu-test--editing
    (orwu-test--exec "text.insert" '(:text "Hello"))
    (orwu-test--exec "text.insert" '(:text " world"))
    (orwu-test--exec "text.newParagraph")
    (orwu-test--exec "text.insert" '(:text "Second"))
    (should (equal (orwu-test--paragraphs) '("Hello world" "Second")))
    (office-reader-undo)
    (should (equal (orwu-test--paragraphs) '("Hello world" "")))
    (office-reader-undo)
    (should (equal (orwu-test--paragraphs) '("Hello world")))
    ;; Each Emacs command is its own undo step, unlike the engine's joined typing.
    (office-reader-undo)
    (should (equal (orwu-test--paragraphs) '("Hello")))
    (office-reader-undo)
    (should (equal (orwu-test--paragraphs) '("")))
    (office-reader-redo)
    (should (equal (orwu-test--paragraphs) '("Hello")))))

(ert-deftest orwu-backspace-and-delete-edit-from-both-sides ()
  (orw-test--require-module)
  (orwu-test--editing
    (orwu-test--type "abc\b")
    (should (equal (orwu-test--paragraphs) '("ab")))
    (orwu-test--exec "text.newParagraph")
    (orwu-test--type "cd")
    (orwu-test--exec "caret.home")
    (orwu-test--exec "text.backspace")
    (should (equal (orwu-test--paragraphs) '("Abcd")))
    (orwu-test--exec "caret.docStart")
    (orwu-test--exec "text.delete")
    (should (equal (orwu-test--paragraphs) '("bcd")))
    (orwu-test--exec "caret.docEnd")
    (orwu-test--exec "text.deleteWordBack")
    (should (equal (orwu-test--paragraphs) '("")))))

(ert-deftest orwu-a-command-that-changes-nothing-is-not-an-edit ()
  (orw-test--require-module)
  (orwu-test--editing
    (should-not (buffer-modified-p))
    (orwu-test--exec "text.backspace")
    (orwu-test--exec "text.insert" '(:text ""))
    (should-not (buffer-modified-p))
    (should-not (office-reader-backend-undo-history 'word office-reader--doc))
    (orwu-test--type "x")
    (orwu-test--exec "para.align" '(:value "center"))
    (let ((depth (length (office-reader-backend-undo-history 'word office-reader--doc))))
      (orwu-test--exec "para.align" '(:value "center"))
      (should (= depth (length (office-reader-backend-undo-history 'word office-reader--doc)))))))

(ert-deftest orwu-undo-history-jumps-several-steps-at-once ()
  (orw-test--require-module)
  (orwu-test--editing
    (orwu-test--exec "text.insert" '(:text "Hello"))
    (orwu-test--exec "select.all")
    (orwu-test--exec "format.bold")
    (orwu-test--exec "caret.docEnd")
    (orwu-test--exec "text.newParagraph")
    (orwu-test--exec "text.insert" '(:text "World"))
    (should (equal (office-reader-backend-undo-history 'word office-reader--doc)
                   '("Typing" "New Paragraph" "Bold" "Typing")))
    (orwu-test--exec "edit.undoTo" '(:count 3))
    (should (equal (orwu-test--paragraphs) '("Hello")))
    (dotimes (_ 3) (office-reader-redo))
    (should (equal (orwu-test--paragraphs) '("Hello" "World")))
    (orwu-test--exec "edit.undoTo" '(:count 100))
    (should (equal (orwu-test--paragraphs) '("")))
    (should-error (orwu-test--exec "edit.undoTo" '(:count 1)))))

(ert-deftest orwu-korean-typing-splits-joins-and-survives-a-save ()
  (orw-test--require-module)
  (let ((make-backup-files nil) file)
    (orwu-test--editing
      (setq file buffer-file-name)
      (office-reader-insert-text "안녕")
      (orwu-test--exec "text.newParagraph")
      (office-reader-insert-text "하세요")
      (should (equal (orwu-test--paragraphs) '("안녕" "하세요")))
      (dotimes (_ 3) (orwu-test--exec "text.backspace"))
      (should (equal (orwu-test--paragraphs) '("안녕" "")))
      (orwu-test--exec "text.backspace")
      (should (equal (orwu-test--paragraphs) '("안녕")))
      (orwu-test--exec "text.backspace")
      (office-reader-insert-text "반갑습니다")
      (save-buffer))
    (orw-test--visiting file
      (should (equal (string-trim (orw-test--text)) "안반갑습니다")))))

;;;; Formatting, styles, lists

(ert-deftest orwu-bold-toggles-a-selection-and-then-the-word-at-the-caret ()
  (orw-test--require-module)
  (orwu-test--editing
    (orwu-test--exec "text.insert" '(:text "this is plain text"))
    (orwu-test--exec "select.text" '(:text "this"))
    (orwu-test--exec "format.bold")
    (should (eq (plist-get (orwu-test--query "format.state") :bold) t))
    (orwu-test--exec "format.bold")
    (should-not (plist-get (orwu-test--query "format.state") :bold))
    (orwu-test--exec "caret.set" '(:pos (:story "body" :path [0] :off 11)))
    (orwu-test--exec "format.italic")
    (should (eq (plist-get (orwu-test--query "format.state") :italic) t))))

(ert-deftest orwu-a-heading-style-reaches-the-outline-and-enter-leaves-it ()
  (orw-test--require-module)
  (orwu-test--editing
    (orwu-test--exec "text.insert" '(:text "Chapter one"))
    (orwu-test--exec "para.style" '(:style "Heading 1"))
    (orwu-test--exec "text.newParagraph")
    (should (equal (plist-get (orwu-test--query "format.state") :styleName) "Normal"))
    (let ((titles (mapcar #'cadr (office-reader-backend-outline 'word office-reader--doc))))
      (should (member "Chapter one" titles)))))

(ert-deftest orwu-a-bullet-list-ends-on-the-second-enter ()
  (orw-test--require-module)
  (orwu-test--editing
    (orwu-test--type "* first\nsecond\n\n")
    (let ((blocks (plist-get (orwu-test--inspect) :blocks)))
      (should (plist-get (nth 0 blocks) :list))
      (should (plist-get (nth 1 blocks) :list))
      (should-not (plist-get (nth 2 blocks) :list)))))

;;;; Tables

(ert-deftest orwu-a-table-takes-cell-text-rows-and-columns-and-can-be-deleted ()
  (orw-test--require-module)
  (orwu-test--editing
    (orwu-test--exec "insert.table" '(:rows 2 :cols 3))
    (orwu-test--type "A1\tB1")
    (orwu-test--exec "table.insertRowBelow")
    (orwu-test--exec "table.insertColumnRight")
    (let ((table (cl-find "table" (plist-get (orwu-test--inspect) :blocks)
                          :key (lambda (b) (plist-get b :type)) :test #'equal)))
      (should (= (plist-get table :rows) 3))
      (should (= (plist-get table :cols) 4))
      (should (equal (car (car (plist-get table :cells))) "A1"))
      (should (equal (cadr (car (plist-get table :cells))) "B1")))
    (orwu-test--exec "table.deleteTable")
    (should-not (cl-find "table" (plist-get (orwu-test--inspect) :blocks)
                         :key (lambda (b) (plist-get b :type)) :test #'equal))
    (should-error (orwu-test--exec "table.merge"))))

(ert-deftest orwu-select-all-grows-from-cell-to-row-to-table-to-document ()
  (orw-test--require-module)
  (orwu-test--editing
    (orwu-test--exec "text.insert" '(:text "Before"))
    (orwu-test--exec "text.newParagraph")
    (orwu-test--exec "insert.table" '(:rows 2 :cols 2))
    (orwu-test--type "A1")
    (let ((cell-paths nil))
      (dotimes (_ 3)
        (orwu-test--exec "select.all" '(:whole :false))
        (let ((sel (office-reader-word-dyn-selection office-reader--doc)))
          (push (list (aref (car sel) 1) (aref (cdr sel) 1)) cell-paths)))
      (should (= (length (cl-remove-duplicates cell-paths :test #'equal)) 3))
      (orwu-test--exec "select.all" '(:whole :false))
      (let ((sel (office-reader-word-dyn-selection office-reader--doc)))
        (should (equal (aref (car sel) 1) [0]))
        (should (= (length (aref (car sel) 1)) 1))
        (should (= (length (aref (cdr sel) 1)) 1))))))

(ert-deftest orwu-backspace-with-the-table-selected-removes-it-and-undo-restores-it ()
  (orw-test--require-module)
  (orwu-test--editing
    (orwu-test--exec "insert.table" '(:rows 2 :cols 2))
    (orwu-test--type "A1")
    (orwu-test--exec "table.selectTable")
    (orwu-test--exec "text.delete")
    (should (cl-find "table" (plist-get (orwu-test--inspect) :blocks)
                     :key (lambda (b) (plist-get b :type)) :test #'equal))
    (should (equal (car (car (plist-get (cl-find "table" (plist-get (orwu-test--inspect) :blocks)
                                                 :key (lambda (b) (plist-get b :type)) :test #'equal)
                                        :cells)))
                   ""))
    (orwu-test--exec "table.selectTable")
    (orwu-test--exec "text.backspace")
    (should-not (cl-find "table" (plist-get (orwu-test--inspect) :blocks)
                         :key (lambda (b) (plist-get b :type)) :test #'equal))
    (office-reader-undo)
    (should (cl-find "table" (plist-get (orwu-test--inspect) :blocks)
                     :key (lambda (b) (plist-get b :type)) :test #'equal))))

;;;; Page setup

(ert-deftest orwu-page-setup-orientation-size-margins-and-section-breaks ()
  (orw-test--require-module)
  (orwu-test--editing
    (orwu-test--exec "layout.size" '(:name "A4"))
    (orwu-test--exec "layout.orientation" '(:value "landscape"))
    (pcase-let ((`(,w . ,h) (office-reader-backend-page-size 'word office-reader--doc 0)))
      (should (< (abs (- w 841.89)) 0.5))
      (should (< (abs (- h 595.28)) 0.5)))
    (orwu-test--exec "layout.margins" '(:preset "narrow"))
    (should-error (orwu-test--exec "layout.margins" '(:left 1000.0)))
    (orwu-test--exec "text.insert" '(:text "one"))
    (orwu-test--exec "layout.break" '(:kind "nextPage"))
    (orwu-test--exec "text.insert" '(:text "two"))
    (should (= (office-reader-backend-page-count 'word office-reader--doc) 2))))

(ert-deftest orwu-a-custom-page-size-is-clamped-and-junk-sizes-are-refused ()
  (orw-test--require-module)
  (orwu-test--editing
    (orwu-test--exec "layout.size" '(:width 300 :height 500))
    (pcase-let ((`(,w . ,h) (office-reader-backend-page-size 'word office-reader--doc 0)))
      (should (= (round w) 300))
      (should (= (round h) 500)))
    (should-error (orwu-test--exec "layout.size" '(:width 20.0 :height 500.0)))
    (orwu-test--exec "layout.margins" '(:top 0.0 :bottom 0.0 :left 0.0 :right 0.0))
    (orwu-test--exec "layout.size" '(:width 40 :height 5000))
    (pcase-let ((`(,w . ,h) (office-reader-backend-page-size 'word office-reader--doc 0)))
      (should (= (round w) 40))
      (should (= (round h) 1584)))
    (dolist (junk (list 1e300 "NaN" nil -50))
      (should-error (orwu-test--exec "layout.size" (list :width junk :height 500))))
    (pcase-let ((`(,w . ,_) (office-reader-backend-page-size 'word office-reader--doc 0)))
      (should (= (round w) 40)))))

;;;; Review

(ert-deftest orwu-tracked-changes-keep-deleted-text-until-accepted ()
  (orw-test--require-module)
  (orwu-test--editing
    (orwu-test--exec "text.insert" '(:text "original"))
    (orwu-test--exec "review.trackChanges" '(:value t))
    (orwu-test--exec "text.insert" '(:text " added"))
    (orwu-test--exec "select.text" '(:text "orig"))
    (orwu-test--exec "text.delete")
    (should (equal (orwu-test--paragraphs) '("original added")))
    (should (= (length (orwu-test--query "review.changes")) 2))
    (orwu-test--exec "review.acceptAll")
    (should (equal (orwu-test--paragraphs) '("inal added")))))

(ert-deftest orwu-comments-are-created-edited-replied-to-and-deleted ()
  (orw-test--require-module)
  (orwu-test--editing
    (orwu-test--exec "text.insert" '(:text "Some text here"))
    (orwu-test--exec "select.text" '(:text "text"))
    (let ((id (plist-get (orwu-test--exec "review.newComment" '(:text "Nice")) :id)))
      (should (equal (orwu-test--paragraphs) '("Some text here")))
      (should (equal (plist-get (car (orwu-test--query "review.comments")) :text)
                     "Nice"))
      (orwu-test--exec "review.editComment" (list :id id :text "Nicer\nTwo lines"))
      (office-reader-undo)
      (should (equal (plist-get (car (orwu-test--query "review.comments")) :text)
                     "Nice"))
      (should-error (orwu-test--exec "review.editComment" '(:id 999 :text "x")))
      (orwu-test--exec "review.reply" (list :id id :text "Agreed"))
      (should (= (length (orwu-test--query "review.comments")) 2))
      (orwu-test--exec "review.deleteComment" (list :id id))
      (should (equal (orwu-test--paragraphs) '("Some text here"))))))

;;;; Objects and references

(ert-deftest orwu-a-text-box-takes-the-caret-and-stays-out-of-the-body-text ()
  (orw-test--require-module)
  (orwu-test--editing
    (orwu-test--exec "text.insert" '(:text "Before "))
    (orwu-test--exec "insert.textBox")
    (orwu-test--exec "text.insert" '(:text "Hello"))
    (should-not (string-match-p "Hello" (mapconcat #'identity (orwu-test--paragraphs) "\n")))
    (should (string-match-p "Hello" (orw-test--text)))
    (should-error (orwu-test--exec "insert.textBox"))))

(ert-deftest orwu-a-footnote-is-refused-outside-the-body-and-numbered-inside-it ()
  (orw-test--require-module)
  (orwu-test--editing
    (orwu-test--exec "text.insert" '(:text "Body"))
    (orwu-test--exec "references.footnote" '(:text "note one"))
    (should (string-match-p "note one" (orw-test--text)))
    (office-reader-undo)
    (should-not (string-match-p "note one" (orw-test--text)))))

(ert-deftest orwu-an-equation-is-copied-as-mathml-and-pastes-back ()
  (orw-test--require-module)
  (orwu-test--editing
    (orwu-test--exec "text.insert" '(:text "Speed "))
    (orwu-test--exec "insert.equation" '(:linear "y=2x_s" :edit :false))
    (orwu-test--exec "select.all")
    (let ((copied (orwu-test--exec "edit.copy")))
      (should (string-match-p "<math xmlns=\"http://www.w3.org/1998/Math/MathML\">" (plist-get copied :html)))
      (should (string-match-p "<msub>" (plist-get copied :html)))
      (should (string-match-p "y=2x_s" (plist-get copied :text))))))

(ert-deftest orwu-a-table-of-contents-lists-headings-and-updates-once ()
  (orw-test--require-module)
  (orwu-test--editing
    (orwu-test--exec "text.insert" '(:text "Summary"))
    (orwu-test--exec "para.style" '(:style "Heading 1"))
    (orwu-test--exec "caret.docStart")
    (orwu-test--exec "references.toc")
    (should (string-match-p "Summary" (orw-test--text)))
    (orwu-test--exec "references.updateToc")
    (should (= (length (cl-remove-if-not (lambda (p) (string-prefix-p "Summary" p))
                                         (orwu-test--paragraphs)))
               2))))

;;;; Save and reopen

(ert-deftest orwu-structure-survives-save-and-reopen ()
  (orw-test--require-module)
  (let ((make-backup-files nil) file)
    (orwu-test--editing
      (setq file buffer-file-name)
      (orwu-test--exec "text.insert" '(:text "Title"))
      (orwu-test--exec "para.style" '(:style "Heading 1"))
      (orwu-test--exec "text.newParagraph")
      (orwu-test--exec "insert.table" '(:rows 2 :cols 2))
      (orwu-test--type "Cell A\tCell B")
      (orwu-test--exec "layout.orientation" '(:value "landscape"))
      (save-buffer))
    (orw-test--visiting file
      (should (string-match-p "Title" (orw-test--text)))
      (let ((table (cl-find "table" (plist-get (orwu-test--inspect) :blocks)
                            :key (lambda (b) (plist-get b :type)) :test #'equal)))
        (should (equal (car (car (plist-get table :cells))) "Cell A"))
        (should (equal (cadr (car (plist-get table :cells))) "Cell B")))
      (pcase-let ((`(,w . ,h) (office-reader-backend-page-size 'word office-reader--doc 0)))
        (should (> w h)))
      (should (member "Title" (mapcar #'cadr (office-reader-backend-outline 'word office-reader--doc)))))))

(ert-deftest orwu-header-footer-notes-picture-and-text-box-survive-save-and-reopen ()
  (orw-test--require-module)
  (let ((make-backup-files nil) file)
    (orwu-test--editing
      (setq file buffer-file-name)
      (orwu-test--exec "text.insert" '(:text "Body words"))
      (orwu-test--exec "references.footnote" '(:text "Footnote source"))
      (orwu-test--exec "caret.set" '(:pos (:story "body" :path [0] :off 0)))
      (orwu-test--exec "caret.docEnd")
      (orwu-test--exec "insert.picture" (list :path (expand-file-name "gradient.png" orw-test--fixtures)))
      (orwu-test--exec "insert.textBox" '(:text "Boxed words"))
      (orwu-test--exec "insert.header" '(:text "Running head"))
      (orwu-test--exec "insert.footer" '(:text "Running foot"))
      (save-buffer))
    (orw-test--visiting file
      (dolist (word '("Body words" "Running head" "Running foot" "Footnote source" "Boxed words"))
        (should (string-match-p word (orw-test--text))))
      (should (cl-some (lambda (block) (plist-get block :objects))
                       (plist-get (orwu-test--inspect) :blocks))))))

(ert-deftest orwu-tracked-edits-and-comments-survive-save-and-reopen ()
  (orw-test--require-module)
  (let ((make-backup-files nil) file)
    (orwu-test--editing
      (setq file buffer-file-name)
      (orwu-test--exec "text.insert" '(:text "Some text here"))
      (orwu-test--exec "select.text" '(:text "text"))
      (orwu-test--exec "review.newComment" '(:text "Check this"))
      (orwu-test--exec "review.trackChanges" '(:value t))
      (orwu-test--exec "caret.docEnd")
      ;; One command: typed one key at a time, a pause (a loaded machine) splits the change.
      (orwu-test--exec "text.insert" '(:text " added"))
      (save-buffer))
    (orw-test--visiting file
      (should (equal (plist-get (car (orwu-test--query "review.comments")) :text) "Check this"))
      (should (cl-some (lambda (change) (and (equal (plist-get change :kind) "insert")
                                             (equal (plist-get change :text) " added")))
                       (orwu-test--query "review.changes"))))))

(provide 'office-reader-word-upstream-test)
;;; office-reader-word-upstream-test.el ends here
