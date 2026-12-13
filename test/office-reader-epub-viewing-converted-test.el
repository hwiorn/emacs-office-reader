;;; office-reader-epub-viewing-converted-test.el --- MOBI, AZW3, FB2 and KEPUB books through the EPUB mode  -*- lexical-binding: t; -*-
;; Named to sort after office-reader-epub-test.el, whose helpers it requires.

;; Every fixture is a real book (test/fixtures/{mobi,azw3,fb2,kepub}/SOURCES.md) opened with
;; `find-file'.  MOBI, AZW3 and FB2 read as EPUB and are read-only; Save As EPUB gives a book
;; that reopens and edits.  KFX, Topaz and DRM files are refused by name, from real files with
;; one header field changed or synthetic headers.  The refusal-only extensions open nothing.

(require 'ert)
(require 'cl-lib)
(require 'office-reader-epub)
(require 'office-reader-epub-test)

(defconst orec--root
  (expand-file-name "fixtures/" (file-name-directory (or load-file-name buffer-file-name))))

(defun orec--fixture (dir name)
  (expand-file-name name (expand-file-name dir orec--root)))

(defun orec--copy (dir name &optional as)
  "A copy of fixture NAME of DIR in a fresh directory, named AS (default NAME)."
  (let* ((dir* (make-temp-file "orec" t))
         (dest (expand-file-name (or as name) dir*)))
    (copy-file (orec--fixture dir name) dest)
    dest))

(defmacro orec--with (dir name &rest body)
  "Visit a copy of fixture NAME of DIR and run BODY there; FILE is the copy."
  (declare (indent 2))
  `(progn
     (orep-test--require-module)
     (orep-test--with-places
       (let ((file (orec--copy ,dir ,name)))
         (orep-test--visiting file ,@body)))))

(defun orec--text ()
  (buffer-substring-no-properties (point-min) (point-max)))

(defun orec--chapter-text (index)
  (office-reader-epub-goto index)
  (orec--text))

(defun orec--titles ()
  "The labels of the book's table of contents, depth first."
  (let (out)
    (cl-labels ((walk (nodes)
                  (dolist (n nodes) (push (plist-get n :label) out) (walk (plist-get n :children)))))
      (walk office-reader-epub--toc))
    (nreverse out)))

(defun orec--never-asks ()
  (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) (error "asked yes-or-no-p")))
            ((symbol-function 'y-or-n-p) (lambda (&rest _) (error "asked y-or-n-p"))))
    nil))

;;;; Registration

(ert-deftest orec-extensions-open-in-the-epub-or-azw4-mode ()
  (dolist (ext '("mobi" "prc" "azw" "azw3" "kf8" "fb2" "fb2.zip" "kfx" "kpf" "azw8" "tpz" "azw1"
                 "MOBI" "Azw3" "FB2.ZIP"))
    (should (eq (assoc-default (concat "book." ext) auto-mode-alist #'string-match-p)
                'office-reader-epub-mode)))
  (should (eq (assoc-default "book.azw4" auto-mode-alist #'string-match-p) 'office-reader-azw4-mode))
  (dolist (name '("book.mobix" "book.fb2x" "book.azw5" "mobi" "book.fb2.gz"))
    (should-not (memq (assoc-default name auto-mode-alist #'string-match-p)
                      '(office-reader-epub-mode office-reader-azw4-mode))))
  (should (string-match-p (plist-get (alist-get 'epub office-reader-formats) :regexp) "a.fb2.zip"))
  (should (alist-get 'azw4 office-reader-formats)))

;;;; Reading

(ert-deftest orec-mobi-reads-as-an-epub ()
  (orec--with "mobi" "yellow-wallpaper-gutenberg.mobi"
    (should (eq major-mode 'office-reader-epub-mode))
    (should buffer-read-only)
    (should (equal "mobi" (office-reader-epub-dyn-origin office-reader--doc)))
    (should (= 6 (office-reader-page-count)))
    (should (string-match-p "ancestral halls" (orec--chapter-text 2)))
    (should (equal '("The Yellow Wallpaper" "THE FULL PROJECT GUTENBERG™ LICENSE") (orec--titles)))
    (should (equal "The Yellow Wallpaper"
                   (car (plist-get (office-reader-epub-dyn-metadata office-reader--doc) :title))))))

(ert-deftest orec-azw3-reads-as-an-epub-with-images ()
  (orec--with "azw3" "epictetus-short-works-standard-ebooks.azw3"
    (should (eq major-mode 'office-reader-epub-mode))
    (should (equal "azw3" (office-reader-epub-dyn-origin office-reader--doc)))
    (should (= 7 (office-reader-page-count)))
    (should (string-match-p "Of things some are in our power" (orec--chapter-text 2)))
    (should (cl-some (lambda (image) (string-match-p "\\.png\\'" image))
                     (office-reader-epub-dyn-images office-reader--doc)))
    (should (equal '("Titlepage" "Imprint" "The Enchiridion" "Fragments" "Endnotes" "Colophon" "Uncopyright")
                   (cl-remove-if-not (lambda (l) (member l '("Titlepage" "Imprint" "The Enchiridion" "Fragments" "Endnotes" "Colophon" "Uncopyright")))
                                     (orec--titles))))))

(ert-deftest orec-the-noisy-mobi-toc-becomes-a-tree-in-the-outline ()
  (orec--with "mobi" "epictetus-short-works-boko.mobi"
    (let ((outline (office-reader-backend-outline 'epub office-reader--doc)))
      (should (= 243 (length outline)))
      (should (equal (list 1 "The Enchiridion") (butlast (nth 2 outline))))
      (should (equal (list 2 "I") (butlast (nth 3 outline))))
      (should (= 9 (cl-count 1 outline :key #'car))))))

(ert-deftest orec-cyrillic-mobi-text-and-search ()
  (orec--with "mobi" "skorina-ecclesiastes.mobi"
    (should (= 18 (office-reader-page-count)))
    (should (string-match-p "Еклесиастес или Соборник" (orec--chapter-text 0)))
    (let ((hits (office-reader-epub--search-book "Суета над суетами")))
      (should (> (length hits) 2)))))

(ert-deftest orec-fb2-reads-with-cover-and-chapters ()
  (orec--with "fb2" "skorina-ecclesiastes.fb2"
    (should (eq major-mode 'office-reader-epub-mode))
    (should (equal "fb2" (office-reader-epub-dyn-origin office-reader--doc)))
    (should (= 18 (office-reader-page-count)))
    (should (string-match-p "Суета над суетами, рече Соборник" (orec--chapter-text 5)))
    (should (equal "Глава 1." (nth 5 (orec--titles))))
    (should (office-reader-epub-dyn-cover office-reader--doc))))

(ert-deftest orec-fb2-zip-reads-like-the-fb2 ()
  (orec--with "fb2" "skorina-ecclesiastes.fb2.zip"
    (should (eq major-mode 'office-reader-epub-mode))
    (should (equal "fb2" (office-reader-epub-dyn-origin office-reader--doc)))
    (should (= 18 (office-reader-page-count)))))

(ert-deftest orec-real-kepub-reads-without-span-breaks ()
  (orec--with "kepub" "epictetus-short-works-standard-ebooks.kepub.epub"
    (should (equal "epub" (office-reader-epub-dyn-origin office-reader--doc)))
    (should (= 7 (office-reader-page-count)))
    (should (string-match-p "Of things some are in our power, and others are not\\. In our power are opinion"
                            (orec--chapter-text 2)))
    (should-not (string-match-p "kobo" (orec--chapter-text 2)))
    (should (= 1 (how-many "Of things some are in our power" (point-min) (point-max))))
    (should (cl-find "The Enchiridion" (office-reader-backend-outline 'epub office-reader--doc)
                     :key #'cadr :test #'equal))))

(ert-deftest orec-position-is-saved-and-restored-for-a-mobi ()
  (orep-test--require-module)
  (orep-test--with-places
    (let ((file (orec--copy "mobi" "yellow-wallpaper-gutenberg.mobi")) cfi)
      (orep-test--visiting file
        (office-reader-epub-goto 2)
        (orep-test--goto-text "really fond of the room")
        (setq cfi (office-reader-epub-cfi-at)))
      (orep-test--visiting file
        (should (= 2 office-reader-epub--chapter))
        (should (looking-at "really fond of the room"))
        (should (equal cfi (office-reader-epub-cfi-at)))))))

(ert-deftest orec-footnote-popup-works-in-a-converted-fb2-notes-body ()
  (orep-test--require-module)
  (orep-test--with-places
    (let ((file (make-temp-file "orec-notes" nil ".fb2")))
      (with-temp-file file
        (insert "<?xml version=\"1.0\" encoding=\"utf-8\"?><FictionBook xmlns=\"http://www.gribuser.ru/xml/fictionbook/2.0\" xmlns:l=\"http://www.w3.org/1999/xlink\"><description><title-info><book-title>N</book-title><lang>en</lang></title-info></description><body><section><title><p>One</p></title><p>Text<a l:href=\"#n1\" type=\"note\">[1]</a> more.</p></section></body><body name=\"notes\"><section id=\"n1\"><title><p>1</p></title><p>The footnote text.</p></section></body></FictionBook>"))
      (orep-test--visiting file
        (office-reader-epub-goto 1)
        (orep-test--goto-text "[1]")
        (should (get-text-property (point) 'office-reader-epub-noteref))
        (should (equal "1 The footnote text." (office-reader-epub-footnote-popup)))))))

;;;; Read-only and Save As EPUB

(ert-deftest orec-converted-books-refuse-edits-and-saving-in-place ()
  (dolist (spec '(("mobi" "yellow-wallpaper-gutenberg.mobi" "MOBI")
                  ("azw3" "yellow-wallpaper-gutenberg.azw3" "AZW3")
                  ("fb2" "skorina-ecclesiastes.fb2" "FB2")))
    (orec--with (nth 0 spec) (nth 1 spec)
      (let ((before (with-temp-buffer (set-buffer-multibyte nil) (insert-file-contents-literally file) (buffer-string))))
        (should (office-reader-epub--converted-p office-reader--doc))
        (should-not (office-reader-backend-editable-p 'epub office-reader--doc))
        (let ((shown nil))
          (cl-letf (((symbol-function 'message) (lambda (fmt &rest args) (push (apply #'format fmt args) shown))))
            (office-reader-toggle-read-only))
          (should buffer-read-only)
          (should (cl-some (lambda (m) (string-match-p (format "%s books are read-only.*Save As EPUB" (nth 2 spec)) m))
                           shown)))
        (let ((err (should-error (office-reader-epub--require-editing) :type 'user-error)))
          (should (string-match-p "Save As EPUB" (cadr err))))
        (let ((err (should-error (office-reader-save) :type 'user-error)))
          (should (string-match-p "Save As EPUB" (cadr err))))
        (should (equal before (with-temp-buffer (set-buffer-multibyte nil) (insert-file-contents-literally file) (buffer-string))))
        (should-not (cl-find-if (lambda (f) (string-prefix-p ".office-reader-safety" f))
                                (directory-files (file-name-directory file))))))))

(defun orec--edit-rows ()
  "The ids of the rows of command-map/epub.eld that only exist in edit mode."
  (with-temp-buffer
    (insert-file-contents (expand-file-name "../../command-map/epub.eld" orec--root))
    (cl-loop for row in (read (current-buffer))
             when (eq (plist-get row :mode) 'edit) collect (plist-get row :id))))

(ert-deftest orec-every-edit-row-of-the-map-refuses-a-converted-book ()
  "Each edit-only command either refuses with the Save As EPUB hint or does nothing to the book."
  (orec--with "mobi" "yellow-wallpaper-gutenberg.mobi"
    (let ((rows (orec--edit-rows)) (refused 0))
      (should (>= (length rows) 12))
      (dolist (id rows)
        (let ((command (intern (concat "office-reader-epub-" (string-remove-prefix "ui." id)))))
          (should (commandp command))
          (cl-letf (((symbol-function 'read-string) (lambda (&rest _) (error "prompt")))
                    ((symbol-function 'completing-read) (lambda (&rest _) (error "prompt")))
                    ((symbol-function 'read-file-name) (lambda (&rest _) (error "prompt"))))
            (condition-case err
                (call-interactively command)
              (user-error
               (when (string-match-p "Save As EPUB" (cadr err)) (cl-incf refused)))))))
      (should (>= refused 9))
      (should-not (office-reader-epub-dyn-modified-p office-reader--doc))
      (should (zerop (hash-table-count office-reader-epub--sources)))
      (should-not (buffer-modified-p)))))

(ert-deftest orec-save-as-epub-writes-a-book-that-reopens-and-edits ()
  (dolist (spec '(("mobi" "yellow-wallpaper-gutenberg.mobi" 6 "ancestral halls")
                  ("azw3" "epictetus-short-works-standard-ebooks.azw3" 7 "Of things some are in our power")
                  ("fb2" "skorina-ecclesiastes.fb2" 18 "Суета над суетами")
                  ("fb2" "skorina-ecclesiastes.fb2.zip" 18 "Суета над суетами")))
    (orec--with (nth 0 spec) (nth 1 spec)
      (let ((out (expand-file-name "copy.epub" (file-name-directory file)))
            (count (nth 2 spec)))
        (office-reader-write-file out)
        (should (equal buffer-file-name out))
        (should (file-exists-p out))
        (should (equal "epub" (office-reader-epub-dyn-origin office-reader--doc)))
        (should (office-reader-backend-editable-p 'epub office-reader--doc))
        (with-temp-buffer
          (set-buffer-multibyte nil)
          (insert-file-contents-literally out)
          (should (string-prefix-p "PK" (buffer-string)))
          (should (string-match-p "application/epub\\+zip" (buffer-substring 1 120))))
        (orep-test--visiting out
          (should (eq major-mode 'office-reader-epub-mode))
          (should (= count (office-reader-page-count)))
          (should (orec--book-mentions (nth 3 spec)))
          (office-reader-toggle-read-only)
          (should-not buffer-read-only))))))

(defun orec--book-mentions (regexp)
  "Non-nil when some chapter of the visited book matches REGEXP."
  (cl-loop for i below (office-reader-page-count)
           thereis (string-match-p regexp (orec--chapter-text i))))

(ert-deftest orec-save-as-with-another-extension-is-refused-and-writes-nothing ()
  (orec--with "mobi" "yellow-wallpaper-gutenberg.mobi"
    (let ((out (expand-file-name "copy.mobi" (file-name-directory file))))
      (should-error (office-reader-write-file out) :type 'user-error)
      (should-not (file-exists-p out))
      (should (equal (file-truename file) (file-truename buffer-file-name)))
      (should-not (buffer-modified-p)))))

(ert-deftest orec-save-as-epub-is-in-the-save-format-registry-for-epub-books ()
  (require 'office-reader-formats)
  (let ((entry (office-reader-save-format-get 'epub-save)))
    (should (member "epub" (office-reader-save-format-extensions entry)))
    (should (office-reader-save-format-visits entry))))

(ert-deftest orec-dired-convert-writes-an-epub-beside-the-book ()
  (orep-test--require-module)
  (require 'office-reader-dired-actions)
  (dolist (spec '(("mobi" "yellow-wallpaper-gutenberg.mobi") ("azw3" "yellow-wallpaper-gutenberg.azw3")
                  ("fb2" "skorina-ecclesiastes.fb2") ("fb2" "skorina-ecclesiastes.fb2.zip")))
    (let* ((file (orec--copy (nth 0 spec) (nth 1 spec)))
           (written (office-reader-dired-convert (list file) 'epub-save))
           (doc (office-reader-backend-open 'epub (car written) nil)))
      (should (equal "epub" (file-name-extension (car written))))
      (should (equal "epub" (office-reader-epub-dyn-origin doc)))
      (should (> (length (office-reader-epub-dyn-spine doc)) 3)))))

;;;; Refusals

(defun orec--refused (bytes name message)
  "Visit a file NAME holding BYTES; the mode refuses with MESSAGE and leaves no document."
  (orep-test--require-module)
  (let* ((dir (make-temp-file "orec-refuse" t))
         (file (expand-file-name name dir))
         (coding-system-for-write 'binary))
    (with-temp-file file (set-buffer-multibyte nil) (insert bytes))
    (let ((buf (find-file-noselect file)))
      (unwind-protect
          (with-current-buffer buf
            (let ((err (should-error (office-reader-epub-mode) :type 'user-error)))
              (should (equal message (cadr err))))
            (should-not office-reader--doc))
        (kill-buffer buf)))
    (should (equal message (office-reader-epub-dyn-refusal file)))))

(defun orec--mobi-with-crypto (field)
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally (orec--fixture "mobi" "yellow-wallpaper-gutenberg.mobi"))
    (let* ((record0 (+ (ash (char-after 79) 24) (ash (char-after 80) 16)
                       (ash (char-after 81) 8) (char-after 82)))
           (at (+ record0 13)))
      (goto-char at)
      (delete-region at (+ at 2))
      (insert (unibyte-string (ash field -8) (logand field 255))))
    (buffer-string)))

(ert-deftest orec-drm-mobi-is-refused-by-name ()
  (dolist (field '(1 2))
    (orec--refused (orec--mobi-with-crypto field) "locked.mobi"
                   "DRM-protected (Mobipocket encryption); office-reader does not remove DRM")))

(ert-deftest orec-kfx-is-refused-with-a-conversion-hint ()
  (dolist (name '("book.kfx" "book.azw" "book.azw8" "book.kpf"))
    (orec--refused (concat "CONT\x02\x00" (make-string 64 0)) name
                   "KFX is not supported; convert it to EPUB or AZW3 first")))

(ert-deftest orec-drmion-wrapped-kfx-is-refused-as-drm ()
  (dolist (name '("book.kfx" "book.azw"))
    (orec--refused (concat "\xea" "DRMION\xee" (make-string 64 0)) name
                   "DRM-protected (Amazon DRMION); office-reader does not remove DRM")))

(ert-deftest orec-topaz-is-refused-as-drm ()
  (dolist (name '("book.tpz" "book.azw1" "book.azw"))
    (orec--refused (concat "TPZ0\x03\x00\x00\x00 topaz" (make-string 64 0)) name
                   "DRM-protected (Amazon Topaz); office-reader does not remove DRM")))

(ert-deftest orec-a-kpf-package-is-refused ()
  (unless (executable-find "zip") (ert-skip "zip is not installed"))
  (let* ((dir (make-temp-file "orec-kpf" t))
         (entry (expand-file-name "resources/book.kdf" dir))
         (file (expand-file-name "book.kpf" dir)))
    (make-directory (file-name-directory entry))
    (with-temp-file entry (insert "SQLite format 3"))
    (let ((default-directory dir)) (call-process "zip" nil nil nil "-q" "-r" file "resources"))
    (orep-test--require-module)
    (should (equal "KFX is not supported; convert it to EPUB or AZW3 first"
                   (office-reader-epub-dyn-refusal file)))))

(ert-deftest orec-an-azw-that-is-a-mobi-or-azw3-reads-normally ()
  (orep-test--require-module)
  (orep-test--with-places
    (dolist (spec '(("mobi" "yellow-wallpaper-gutenberg.mobi" "mobi")
                    ("azw3" "yellow-wallpaper-gutenberg.azw3" "azw3")))
      (let ((file (orec--copy (nth 0 spec) (nth 1 spec) "book.azw")))
        (orep-test--visiting file
          (should (eq major-mode 'office-reader-epub-mode))
          (should (equal (nth 2 spec) (office-reader-epub-dyn-origin office-reader--doc))))))))

(provide 'office-reader-epub-viewing-converted-test)
;;; office-reader-epub-viewing-converted-test.el ends here
