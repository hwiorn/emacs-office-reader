;;; office-reader-epub-props.el --- Properties pane of the EPUB workspace  -*- lexical-binding: t; -*-

;; Three sections.  Document: the Dublin Core metadata and the cover, set
;; through the book's metadata and cover edits (one undo step each).
;; Chapter: the XHTML <title> (a text edit of the chapter source), the file,
;; and the spine item's linear flag and properties (one undo step each).
;; Element: tag, id, class, style and language of the XHTML element at point
;; in the preview or the chapter source; a change edits the start tag in the
;; chapter source, so it is undone with the source's own undo steps
;; (`office-reader-epub-undo').

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'xmltok)
(require 'nxml-mode)
(require 'office-reader-core)
(require 'office-reader-props)
(require 'office-reader-epub)

(declare-function office-reader-epub-dyn-set-spine-item "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-cover "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-set-cover "office-reader-epub-dyn")
(declare-function office-reader-epub-dyn-images "office-reader-epub-dyn")

(defconst office-reader-epub-props--metadata
  '(("title" "Title" "title") ("creator" "Authors" "creator") ("language" "Language" "language")
    ("identifier" "Identifier" "identifier") ("publisher" "Publisher" "publisher")
    ("date" "Date" "date") ("description" "Description" "description")
    ("subject" "Subjects" "subject"))
  "Pane id, label and Dublin Core element of the metadata fields.")

(defconst office-reader-epub-props--spine-properties
  '("page-spread-left" "page-spread-right" "rendition:layout-reflowable" "rendition:layout-pre-paginated")
  "Spine item properties the pane offers.")

;;;; The element at point

(defvar-local office-reader-epub-props--focus nil
  "Chapter source buffer whose point the pane follows, or nil for the preview.
Set by the last command run in a source buffer, cleared by one in the book.")

(defun office-reader-epub-props--source-window-buffer ()
  "The chapter source buffer the pane follows, or nil."
  (and (buffer-live-p office-reader-epub-props--focus) office-reader-epub-props--focus))

(defun office-reader-epub-props--attribute-name (attribute)
  "Name of ATTRIBUTE of the tag `xmltok-forward' last read."
  (buffer-substring-no-properties (xmltok-attribute-name-start attribute)
                                  (xmltok-attribute-name-end attribute)))

(defun office-reader-epub-props--tag-at-point ()
  "Plist of the start tag of the element enclosing point of this source buffer, or nil.
Point moves to the start of the tag."
  (nxml-ensure-scan-up-to-date)
  (condition-case nil
      (progn
        (nxml-backward-up-element)
        (xmltok-forward)
        (when (memq xmltok-type '(start-tag empty-element))
          (list :start xmltok-start :tag (xmltok-start-tag-qname)
                :attributes (mapcar (lambda (attribute)
                                      (list (office-reader-epub-props--attribute-name attribute)
                                            (xmltok-attribute-value attribute)))
                                    xmltok-attributes))))
    (error nil)))

(defun office-reader-epub-props--element (&optional create)
  "The element at point as a plist (:source :start :tag :attributes), or nil.
It is looked up in the selected chapter source of this book, else at the
preview point.  CREATE lets the lookup open the source buffer of the chapter."
  (if-let* ((src (office-reader-epub-props--source-window-buffer)))
      (with-current-buffer src
        (save-excursion
          (when-let* ((tag (office-reader-epub-props--tag-at-point)))
            (plist-put tag :source src))))
    (let ((index (office-reader-epub--chapter-at)))
      (when-let* ((src (office-reader-epub--source-buffer index create))
                  (offset (office-reader-epub--source-offset (point))))
        (with-current-buffer src
          (save-excursion
            (goto-char (1+ offset))
            (when-let* ((tag (office-reader-epub-props--tag-at-point)))
              (plist-put tag :source src))))))))

(defun office-reader-epub-props--attribute (element &rest names)
  "Value of the first of NAMES that ELEMENT (from `--element') carries, or nil."
  (cl-some (lambda (name) (cadr (assoc name (plist-get element :attributes)))) names))

(defun office-reader-epub-props--set-attribute (element name value)
  "Set attribute NAME of ELEMENT's start tag to VALUE (removed when empty); apply the source."
  (with-current-buffer (plist-get element :source)
    (let ((office-reader-epub--source-inhibit t))
      (undo-boundary)
      (save-excursion
        (goto-char (plist-get element :start))
        (xmltok-forward)
        (let ((attribute (cl-find name xmltok-attributes :key #'office-reader-epub-props--attribute-name :test #'equal)))
          (cond
           ((and attribute (string-empty-p value))
            (let ((beg (xmltok-attribute-name-start attribute))
                  (end (1+ (xmltok-attribute-value-end attribute))))
              (while (memq (char-before beg) '(?\s ?\t ?\n)) (cl-decf beg))
              (delete-region beg end)))
           (attribute
            (let ((beg (xmltok-attribute-value-start attribute))
                  (end (xmltok-attribute-value-end attribute)))
              (goto-char beg)
              (delete-region beg end)
              (insert (office-reader-epub--escape value))))
           ((not (string-empty-p value))
            (goto-char xmltok-name-end)
            (insert (format " %s=\"%s\"" name (replace-regexp-in-string
                                                "\"" "&quot;" (office-reader-epub--escape value)))))))))
    (office-reader-epub-source-apply)))

;;;; Chapter title

(defun office-reader-epub-props--unescape (text)
  "TEXT with the five predefined XML entities replaced."
  (dolist (pair '(("&lt;" . "<") ("&gt;" . ">") ("&quot;" . "\"") ("&apos;" . "'") ("&amp;" . "&")) text)
    (setq text (replace-regexp-in-string (regexp-quote (car pair)) (cdr pair) text t t))))

(defun office-reader-epub-props--title-region (src)
  "Beginning and end of the text of the <title> in the chapter source SRC, or nil."
  (with-current-buffer src
    (save-excursion
      (goto-char (point-min))
      (when (re-search-forward "<title\\(?:[ \t\n][^>]*\\)?>\\([^<]*\\)</title>" nil t)
        (cons (match-beginning 1) (match-end 1))))))

(defun office-reader-epub-props--set-title (src title)
  "Replace the <title> text of chapter source SRC with TITLE and apply it."
  (let ((region (office-reader-epub-props--title-region src)))
    (unless region
      (user-error "This chapter has no <title> to edit"))
    (with-current-buffer src
      (let ((office-reader-epub--source-inhibit t))
        (undo-boundary)
        (save-excursion
          (goto-char (car region))
          (delete-region (car region) (cdr region))
          (insert (office-reader-epub--escape title))))
      (office-reader-epub-source-apply))))

;;;; Fields

(defun office-reader-epub-props--set-metadata (key values)
  "Set the Dublin Core element KEY to VALUES as one undo step."
  (office-reader-epub-set-metadata key values))

(defun office-reader-epub-props--document-fields ()
  "Fields of the book: metadata and cover."
  (append
   (cl-loop for (id label key) in office-reader-epub-props--metadata
            collect (let ((key key) (label label)
                          (values (office-reader-epub--metadata-values key)))
                      (office-reader-props-field
                       "Document" (concat "doc-" id) label (string-join values "; ")
                       (lambda ()
                         (office-reader-epub-props--set-metadata
                          key (split-string (read-string (format "%s (separate with \"; \"): " label)
                                                         (string-join values "; "))
                                            "; *" t "[ \t]+"))))))
   (list
    (office-reader-props-field
     "Document" "doc-version" "EPUB version"
     (plist-get (office-reader-epub-dyn-metadata office-reader--doc) :version))
    (let ((cover (office-reader-epub-dyn-cover office-reader--doc)))
      (office-reader-props-field
       "Document" "doc-cover" "Cover image" (or cover "none")
       (lambda ()
         (let ((chosen (completing-read "Cover image: "
                                        (cons "none" (office-reader-epub-dyn-images office-reader--doc))
                                        nil t nil nil (or cover "none"))))
           (office-reader-epub-dyn-set-cover office-reader--doc
                                             (unless (equal chosen "none") chosen))
           (set-buffer-modified-p t))))))))

(defun office-reader-epub-props--chapter-fields (index)
  "Fields of the chapter INDEX."
  (let* ((spine (aref office-reader-epub--spine index))
         (src (office-reader-epub--source-buffer index t))
         (region (office-reader-epub-props--title-region src))
         (title (and region
                     (office-reader-epub-props--unescape
                      (with-current-buffer src (buffer-substring-no-properties (car region) (cdr region))))))
         (linear (plist-get spine :linear))
         (properties (plist-get spine :properties))
         (apply (lambda (linear properties)
                  (office-reader-epub-dyn-set-spine-item office-reader--doc index linear properties)
                  (setq office-reader-epub--spine (vconcat (office-reader-epub-dyn-spine office-reader--doc)))
                  (set-buffer-modified-p t))))
    (list
     (office-reader-props-field "Chapter" "chapter-number" "Chapter" (1+ index))
     (office-reader-props-field
      "Chapter" "chapter-title" "Title" title
      (lambda ()
        (office-reader-epub-props--set-title src (read-string "Chapter title: " title))))
     (office-reader-props-field "Chapter" "chapter-file" "File" (plist-get spine :href))
     (office-reader-props-field
      "Chapter" "chapter-linear" "Read in sequence" (if linear t :no)
      (lambda () (funcall apply (not linear) properties)))
     (office-reader-props-field
      "Chapter" "chapter-properties" "Properties" properties
      (lambda ()
        (funcall apply linear
                 (completing-read-multiple
                  "Spine properties: " office-reader-epub-props--spine-properties
                  nil nil (string-join properties ","))))))))

(defun office-reader-epub-props--element-fields (element)
  "Fields of the XHTML ELEMENT."
  (let* ((lang-name (cond ((assoc "xml:lang" (plist-get element :attributes)) "xml:lang")
                          ((assoc "lang" (plist-get element :attributes)) "lang")
                          (t "xml:lang")))
         (attribute (lambda (id label &rest names)
                      (let ((name (or (cl-find-if (lambda (n) (assoc n (plist-get element :attributes))) names)
                                      (car names)))
                            (value (apply #'office-reader-epub-props--attribute element names)))
                        (office-reader-props-field
                         "Element" id label value
                         (lambda ()
                           (office-reader-epub-props--set-attribute
                            element name (read-string (format "%s: " label) value))))))))
    (list
     (office-reader-props-field "Element" "element-tag" "Tag" (plist-get element :tag))
     (funcall attribute "element-id" "Id" "id")
     (funcall attribute "element-class" "Class" "class")
     (funcall attribute "element-style" "Style" "style")
     (let ((value (office-reader-epub-props--attribute element "xml:lang" "lang")))
       (office-reader-props-field
        "Element" "element-lang" "Language" value
        (lambda ()
          (office-reader-epub-props--set-attribute
           element lang-name (read-string "Language (BCP 47): " value))))))))

(defun office-reader-epub-props-fields ()
  "All fields of the properties pane for the book at point."
  (append
   (when-let* ((element (office-reader-epub-props--element t)))
     (office-reader-epub-props--element-fields element))
   (when (> (office-reader-epub--count) 0)
     (office-reader-epub-props--chapter-fields (office-reader-epub--chapter-at)))
   (office-reader-epub-props--document-fields)))

(defun office-reader-epub-props-signature ()
  "A value that changes when point, the chapter or the book changes."
  (list (point) (office-reader-epub--chapter-at) (buffer-chars-modified-tick)
        (and (office-reader-epub-props--source-window-buffer)
             (with-current-buffer (office-reader-epub-props--source-window-buffer)
               (list (point) (buffer-chars-modified-tick))))
        (office-reader-epub-dyn-undo-labels office-reader--doc)))

(office-reader-props-register 'epub #'office-reader-epub-props-fields #'office-reader-epub-props-signature)

(defun office-reader-epub-props--follow-source ()
  "Make point of this chapter source buffer the one the book's pane follows."
  (when (buffer-live-p office-reader-epub--book)
    (let ((src (current-buffer)))
      (with-current-buffer office-reader-epub--book
        (setq office-reader-epub-props--focus src)
        (office-reader-props--schedule)))))

(defun office-reader-epub-props--follow-preview ()
  "Make point of the preview the one the pane follows."
  (setq office-reader-epub-props--focus nil))

(defun office-reader-epub-properties-pane ()
  "Show or hide the properties pane of the book, chapter and element at point."
  (interactive)
  (office-reader-epub--in-book
    (add-hook 'post-command-hook #'office-reader-epub-props--follow-preview nil t)
    (office-reader-props-toggle)))

(add-hook 'office-reader-epub-source-mode-hook
          (lambda () (add-hook 'post-command-hook #'office-reader-epub-props--follow-source nil t)))

;;;; Mode line language

(defun office-reader-epub-props--language ()
  "Language at point (the element's xml:lang) or of the book (dc:language), with its origin."
  (let* ((index (office-reader-epub--chapter-at))
         (element (when (or (office-reader-epub-props--source-window-buffer)
                            (office-reader-epub--source-buffer index))
                    (office-reader-epub-props--element)))
         (own (and element (office-reader-epub-props--attribute element "xml:lang" "lang"))))
    (if own
        (cons own element)
      (cons (car (office-reader-epub--metadata-values "language")) nil))))

(defun office-reader-epub-set-language ()
  "Set the language shown in the mode line: the element's, else the book's."
  (interactive)
  (office-reader-epub--in-book
    (office-reader-epub--require-editing)
    (pcase-let ((`(,language . ,element) (office-reader-epub-props--language)))
      (let ((new (read-string "Language (BCP 47): " language)))
        (if element
            (office-reader-epub-props--set-attribute
             element (if (office-reader-epub-props--attribute element "lang") "lang" "xml:lang") new)
          (office-reader-epub-set-metadata "language" (list new)))))))

(cl-defmethod office-reader-backend-status ((_ (eql epub)) _doc)
  (when-let* ((language (car (office-reader-epub-props--language))))
    (office-reader-status-button language "mouse-1: set the language"
                                 #'office-reader-epub-set-language)))

(provide 'office-reader-epub-props)
;;; office-reader-epub-props.el ends here
