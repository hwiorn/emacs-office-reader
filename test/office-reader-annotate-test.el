;;; office-reader-annotate-test.el --- Tests for highlights and annotations -*- lexical-binding: t; -*-

;;; Commentary:

;; Sidecar encodings, discovery and org-noter reading need no module; the
;; PDF tests drive a real document (select, highlight, note, reopen, share).

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'office-reader)
(require 'office-reader-core)
(require 'office-reader-annotate)

(defun orann-test--dir ()
  "A new temporary directory."
  (file-name-as-directory (make-temp-file "orann" t)))

(defconst orann-test--tricky
  (list :id "a1" :kind "highlight" :location "page=3;rect=72,100.5,200,14;rect=72,116,120,14"
        :quote "Revenue\tgrew \"12%\"\nin Q3 — 매출 東京" :color "green"
        :note "line one\nline two\\with backslash" :author "Tim" :created "2026-12-12T09:30:00+0900"
        :modified "")
  "A record whose text needs escaping in every encoding.")

(ert-deftest orann-locations-round-trip ()
  (dolist (s '("page=3" "page=3;rect=72,100.5,200,14;rect=72,116,120,14"
               "sheet=Budget;range=B2:C4" "slide=4;shape=12" "page=2;vpos=0.4"
               "cfi=epubcfi(/6/8!/4/2[ch1]/10/1:0[;s=b])"))
    (should (equal (office-reader-annotation-format-location
                    (office-reader-annotation-parse-location s))
                   s)))
  (let ((l (office-reader-annotation-parse-location "page=3;rect=1,2,3,4;rect=5,6,7,8")))
    (should (eql (plist-get l :page) 3))
    (should (equal (plist-get l :rects) '((1 2 3 4) (5 6 7 8)))))
  (should (equal (plist-get (office-reader-annotation-parse-location "cfi=epubcfi(/6/4!/2;s=a)") :cfi)
                 "epubcfi(/6/4!/2;s=a)"))
  (should-error (office-reader-annotation-parse-location "page"))
  (should-error (office-reader-annotation-parse-location "rect=1,2"))
  (should-error (office-reader-annotation-parse-location "planet=mars")))

(ert-deftest orann-every-encoding-round-trips-records ()
  (let ((dir (orann-test--dir))
        (second (office-reader-annotation-new 'note "slide=2" "" "Plain note")))
    (dolist (ext '("org" "tsv" "el"))
      (let* ((file (expand-file-name (concat "doc.pdf.annotations." ext) dir))
             (sc (office-reader-annotation-sidecar-create
                  :file file :encoding (intern ext) :document "doc.pdf" :sha256 "abc"
                  :records (list orann-test--tricky second))))
        (office-reader-annotation-write sc)
        (let ((back (office-reader-annotation-read file)))
          (should (equal (office-reader-annotation-sidecar-document back) "doc.pdf"))
          (should (equal (office-reader-annotation-sidecar-sha256 back) "abc"))
          (should (= (length (office-reader-annotation-sidecar-records back)) 2))
          (let ((r (car (office-reader-annotation-sidecar-records back))))
            (dolist (key '(:id :kind :location :color :note :author :created))
              (should (equal (cons ext (plist-get r key))
                             (cons ext (plist-get orann-test--tricky key)))))
            ;; Org keeps the quote's newline as a space (a property is one line).
            (should (equal (replace-regexp-in-string "\n" " " (plist-get r :quote))
                           (replace-regexp-in-string "\n" " " (plist-get orann-test--tricky :quote))))))))
    (delete-directory dir t)))

(ert-deftest orann-el-sidecars-are-read-not-evaluated ()
  (let* ((dir (orann-test--dir))
         (file (expand-file-name "x.annotations.el" dir))
         (marker (expand-file-name "evaluated" dir)))
    (with-temp-file file
      (insert (format "(office-reader-annotations :document \"x\" :records ((:id (write-region \"\" nil %S) :location \"page=1\")))"
                      marker)))
    (let ((r (car (office-reader-annotation-sidecar-records (office-reader-annotation-read file)))))
      (should (stringp (plist-get r :id)))
      (should-not (file-exists-p marker)))
    (with-temp-file file (insert "(progn (delete-file \"x\"))"))
    (should-error (office-reader-annotation-read file))
    (delete-directory dir t)))

(ert-deftest orann-org-updates-keep-what-the-user-wrote ()
  (let* ((dir (orann-test--dir))
         (file (expand-file-name "d.pdf.annotations.org" dir))
         (a (office-reader-annotation-new 'highlight "page=1;rect=1,2,3,4" "Alpha"))
         (b (office-reader-annotation-new 'note "page=2" "Beta" "first note"))
         (sc (office-reader-annotation-sidecar-create :file file :encoding 'org :document "d.pdf"
                                                      :records (list a b))))
    (office-reader-annotation-write sc)
    (with-temp-buffer
      (insert-file-contents file)
      (goto-char (point-max))
      (insert "\n* My own heading\nSomething I typed myself.\n")
      (write-region (point-min) (point-max) file nil 'silent))
    (let ((b2 (plist-put (copy-sequence b) :note "changed note")))
      (setf (office-reader-annotation-sidecar-records sc) (list a b2))
      (office-reader-annotation-write sc (list b2)))
    (office-reader-annotation-write sc nil (list (plist-get a :id)))
    (let ((text (with-temp-buffer (insert-file-contents file) (buffer-string)))
          (back (office-reader-annotation-read file)))
      (should (string-search "Something I typed myself." text))
      (should-not (string-search "Alpha" text))
      (should (equal (mapcar (lambda (r) (plist-get r :note))
                             (office-reader-annotation-sidecar-records back))
                     '("changed note"))))
    (delete-directory dir t)))

(ert-deftest orann-org-noter-files-are-shown-read-only ()
  (let* ((dir (orann-test--dir))
         (file (expand-file-name "notes.org" dir)))
    (with-temp-file file
      (insert "* Paper notes\n:PROPERTIES:\n:NOTER_DOCUMENT: paper.pdf\n:END:\n"
              "** Main result\n:PROPERTIES:\n:NOTER_PAGE: 3\n:END:\nThe theorem holds.\n"
              "** A figure\n:PROPERTIES:\n:NOTER_PAGE: (5 . 0.4)\n:END:\n"))
    (let* ((sc (office-reader-annotation-read file))
           (records (office-reader-annotation-sidecar-records sc)))
      (should (office-reader-annotation-sidecar-read-only sc))
      (should (equal (office-reader-annotation-sidecar-document sc) "paper.pdf"))
      (should (equal (mapcar (lambda (r) (plist-get r :location)) records)
                     '("page=3" "page=5;vpos=0.4")))
      (should (equal (plist-get (car records) :note) "The theorem holds."))
      (should-error (office-reader-annotation-write sc) :type 'user-error))
    (delete-directory dir t)))

(ert-deftest orann-discovery-finds-beside-in-directory-and-org-files ()
  (let* ((dir (orann-test--dir))
         (adir (orann-test--dir))
         (doc (expand-file-name "report.pdf" dir))
         (office-reader-annotation-directory adir)
         (org (expand-file-name "all-notes.org" adir))
         (office-reader-annotation-org-files (list org)))
    (with-temp-file doc (insert "%PDF-1.4 dummy"))
    (office-reader-annotation-write
     (office-reader-annotation-sidecar-create :file (concat doc ".annotations.tsv") :encoding 'tsv
                                              :records (list (office-reader-annotation-new 'note "page=1" "" "beside"))))
    (office-reader-annotation-write
     (office-reader-annotation-sidecar-create :file (expand-file-name "report.pdf.annotations.el" adir)
                                              :encoding 'el
                                              :records (list (office-reader-annotation-new 'note "page=2" "" "central"))))
    (with-temp-file org
      (insert "#+OFFICE_READER_DOCUMENT: report.pdf\n* x\n:PROPERTIES:\n:OR_ID: o1\n:OR_LOCATION: page=4\n:END:\nfrom org\n"))
    (let ((notes (sort (mapcar (lambda (r) (plist-get r :note))
                               (apply #'append (mapcar #'office-reader-annotation-sidecar-records
                                                       (office-reader-annotation-discover doc))))
                       #'string<)))
      (should (equal notes '("beside" "central" "from org"))))
    (delete-directory dir t)
    (delete-directory adir t)))

;;;; PDF documents

(defvar orann-test--fixtures
  (expand-file-name "fixtures/pdf/"
                    (file-name-directory (or load-file-name buffer-file-name))))

(defun orann-test--require-pdf ()
  "Skip unless the PDF module is available."
  (unless (office-reader-module-path 'pdf)
    (if (member "pdf" (split-string (or (getenv "OFFICE_READER_REQUIRE_MODULES") "")))
        (error "The pdf module is required but not built")
      (ert-skip "pdf module not built")))
  (require 'office-reader-pdf))

(defmacro orann-test--visiting (file &rest body)
  "Visit FILE in a buffer with image display stubbed, run BODY, kill it."
  (declare (indent 1))
  `(cl-letf (((symbol-function 'display-images-p) (lambda (&rest _) t))
             ((symbol-function 'image-size) (lambda (&rest _) '(600 . 800))))
     (let ((buf (let ((large-file-warning-threshold nil)) (find-file-noselect ,file))))
       (unwind-protect
           (with-current-buffer buf
             (set-window-buffer (selected-window) buf)
             ,@body)
         (kill-buffer buf)))))

(defun orann-test--select (needle)
  "Select the first page-1 line holding NEEDLE through the PDF selection state."
  (let* ((lines (plist-get (office-reader-pdf--call office-reader--doc "text_lines" '(:page 1)) :lines))
         (line (cl-find-if (lambda (l) (string-search needle (plist-get l :text))) lines))
         (rect (plist-get line :rect)))
    (should rect)
    (let* ((y (/ (+ (nth 1 rect) (nth 3 rect)) 2.0))
           (start (office-reader-pdf-dyn-glyph-at office-reader--doc 0 (+ (nth 0 rect) 1) y))
           (end (office-reader-pdf-dyn-glyph-at office-reader--doc 0 (- (nth 2 rect) 1) y)))
      (should (and start end))
      ;; Set at run time: the PDF adapter (and its struct) loads only when the module exists.
      (setf (cl-struct-slot-value 'office-reader-pdf--state 'selection
                                  (office-reader-pdf--state office-reader--doc))
            (list 0 start end))
      (setq office-reader--selection-rects
            (office-reader-backend-selection-rects 'pdf office-reader--doc)))))

(ert-deftest orann-pdf-highlight-note-reopen-and-share ()
  (orann-test--require-pdf)
  (let* ((dir (orann-test--dir))
         (share (orann-test--dir))
         (doc (expand-file-name "k.pdf" dir))
         (office-reader-annotation-directory (orann-test--dir))
         (office-reader-annotation-format 'org))
    (copy-file (expand-file-name "korean-chrome.pdf" orann-test--fixtures) doc)
    (orann-test--visiting doc
      (orann-test--select "안녕하세요")
      (let ((r (office-reader-annotate-highlight "green")))
        (should (equal (plist-get r :kind) "highlight"))
        (should (string-search "안녕하세요" (plist-get r :quote)))
        (should (string-match-p "\\`page=1;rect=" (plist-get r :location))))
      (office-reader-annotate-note "Check this")
      (should (file-exists-p (concat doc ".annotations.org")))
      (let ((sidecar (office-reader-annotation-read (concat doc ".annotations.org"))))
        (should (equal (office-reader-annotation-sidecar-document sidecar) "k.pdf"))
        (should (equal (office-reader-annotation-sidecar-sha256 sidecar)
                       (office-reader-annotation-document-sha256 doc))))
      ;; Drawn on page 1: the decorations and the SVG layer with the colour.
      (let ((decorations (office-reader--page-decorations 0)))
        (should (cl-some (lambda (d) (equal (plist-get d :color) "#4cd964")) decorations))
        (should (cl-some (lambda (d) (equal (plist-get d :note) "Check this")) decorations)))
      (should-not (office-reader--page-decorations 1))
      ;; The document itself is untouched.
      (should-not (buffer-modified-p))
      (should-not (office-reader-backend-modified-p 'pdf office-reader--doc)))
    ;; Reopening finds the sidecar.
    (orann-test--visiting doc
      (should (= (length (office-reader-annotation-records)) 2))
      (let ((list-buf (office-reader-annotations-list)))
        (with-current-buffer list-buf
          (should (= (length tabulated-list-entries) 2)))
        (kill-buffer list-buf)))
    ;; Sharing: the document and only the sidecar, in another folder.
    (copy-file doc (expand-file-name "k.pdf" share))
    (copy-file (concat doc ".annotations.org") (expand-file-name "k.pdf.annotations.org" share))
    (orann-test--visiting (expand-file-name "k.pdf" share)
      (should (= (length (office-reader-annotation-records)) 2))
      (let ((note (cl-find "note" (office-reader-annotation-records)
                           :key (lambda (r) (plist-get r :kind)) :test #'equal)))
        (office-reader-annotation-edit note "Edited" "pink")
        (should (equal (plist-get (cl-find "note" (office-reader-annotation-records)
                                           :key (lambda (r) (plist-get r :kind)) :test #'equal)
                                  :note)
                       "Edited"))
        (office-reader-annotation-delete (cl-find "highlight" (office-reader-annotation-records)
                                                  :key (lambda (r) (plist-get r :kind)) :test #'equal))
        (should (= (length (office-reader-annotation-records)) 1))))
    (should (= (length (office-reader-annotation-sidecar-records
                        (office-reader-annotation-read (expand-file-name "k.pdf.annotations.org" share))))
               1))
    (dolist (d (list dir share office-reader-annotation-directory)) (delete-directory d t))))

(ert-deftest orann-pdf-loads-a-shared-tsv-and-an-org-noter-file ()
  (orann-test--require-pdf)
  (let* ((dir (orann-test--dir))
         (doc (expand-file-name "k.pdf" dir))
         (tsv (expand-file-name "from-colleague.tsv" dir))
         (noter (expand-file-name "noter.org" dir))
         (office-reader-annotation-directory (orann-test--dir))
         (office-reader-annotation-org-files (list noter)))
    (copy-file (expand-file-name "korean-chrome.pdf" orann-test--fixtures) doc)
    (with-temp-file tsv
      (insert "id\tkind\tlocation\tquote\tcolor\tnote\n"
              "t1\thighlight\tpage=1;rect=50,50,100,20\tsomething\tblue\tfrom a colleague\n"))
    (with-temp-file noter
      (insert "* k\n:PROPERTIES:\n:NOTER_DOCUMENT: k.pdf\n:END:\n** Page note\n:PROPERTIES:\n:NOTER_PAGE: 1\n:END:\nnoter body\n"))
    (orann-test--visiting doc
      (should (equal (mapcar (lambda (r) (plist-get r :note)) (office-reader-annotation-records))
                     '("noter body")))
      (office-reader-annotations-load tsv)
      (should (equal (sort (mapcar (lambda (r) (plist-get r :note)) (office-reader-annotation-records))
                           #'string<)
                     '("from a colleague" "noter body")))
      (should (cl-some (lambda (d) (plist-get d :marker)) (office-reader--page-decorations 0)))
      (should (cl-some (lambda (d) (equal (plist-get d :color) "#5ac8fa")) (office-reader--page-decorations 0)))
      (office-reader-annotations-mode -1)
      (should-not (office-reader--page-decorations 0))
      (office-reader-annotations-mode 1)
      (let ((out (expand-file-name "exported.el" dir)))
        (office-reader-annotations-export out)
        (should (= (length (office-reader-annotation-sidecar-records (office-reader-annotation-read out))) 2))))
    (dolist (d (list dir office-reader-annotation-directory)) (delete-directory d t))))

(ert-deftest orann-svg-draws-decorations-with-notes-on-hover ()
  (let* ((decorations (list (list :bounds '(:x 10 :y 20 :width 30 :height 10) :color "#ff0000"
                                  :opacity 0.35 :note "hello")))
         (svg (office-reader-edit-svg '(png . "x") 100 100 2.0 0 nil nil nil nil decorations))
         (map (office-reader--decoration-map decorations 2.0 2)))
    (should (string-search "<g class=\"annotations\"><rect x=\"20.0\" y=\"40.0\" width=\"60.0\" height=\"20.0\" fill=\"#ff0000\"" svg))
    (should (string-search "<circle" svg))
    (should (equal (car (car map)) '(rect . ((10 . 20) . (40 . 30)))))
    (should (equal (plist-get (nth 2 (car map)) 'help-echo) "hello"))))

(provide 'office-reader-annotate-test)
;;; office-reader-annotate-test.el ends here
