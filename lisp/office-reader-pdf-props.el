;;; office-reader-pdf-props.el --- Properties pane of the PDF workspace  -*- lexical-binding: t; -*-

;; The pane shows the object under the last click: the selected added text
;; or image, else the form field, comment (annotation) or link there, then
;; the page and the document.  Each field is applied through the engine tool
;; that owns it (comment_edit, content_update, form_set_props, link_edit,
;; page_rotate, doc_set_info ...), so every change is one undo step.
;; `comment_list' and `form_fields' do not report a few values that the
;; tools can set (an annotation's border, a form field's tooltip); those
;; fields are set-only and show no value.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'office-reader-core)
(require 'office-reader-props)
(require 'office-reader-pdf)

(defconst office-reader-pdf-props--statuses '("none" "accepted" "rejected" "cancelled" "completed")
  "Review statuses of a comment.")

(defun office-reader-pdf-props--call (tool &optional params)
  "Read-only engine TOOL with PARAMS in the document buffer."
  (office-reader-pdf--call office-reader--doc tool params))

(defun office-reader-pdf-props--exec (tool params)
  "Run engine TOOL with PARAMS as an edit."
  (office-reader-execute tool params))

(defun office-reader-pdf-props--rect-string (rect)
  "RECT (X0 Y0 X1 Y1) as text, to a tenth of a point."
  (and rect (mapconcat (lambda (n) (format "%g" (/ (round (* 10 n)) 10.0))) rect " ")))

(defun office-reader-pdf-props--read-rect (label current)
  "Ask for the rectangle LABEL, showing CURRENT, as a vector of four numbers."
  (let ((numbers (mapcar #'string-to-number
                         (split-string (read-string (format "%s (x0 y0 x1 y1): " label)
                                                    (office-reader-pdf-props--rect-string current))))))
    (unless (= (length numbers) 4)
      (user-error "A rectangle takes four numbers: x0 y0 x1 y1"))
    (vconcat numbers)))

(defun office-reader-pdf-props--flag (value)
  "VALUE of a parsed boolean as t or `:no'."
  (if value t :no))

(defun office-reader-pdf-props--boolean (flag)
  "FLAG as a JSON boolean."
  (if flag t :false))

(defun office-reader-pdf-props--text-field (section id label value apply key &optional kind choices)
  "A field showing VALUE that writes KEY, from a prompt, through APPLY."
  (office-reader-props-field
   section id label value
   (lambda ()
     (funcall apply key (office-reader-props-prompt label value kind choices)))))

(defun office-reader-pdf-props--toggle (section id label value apply key)
  "A yes/no field that flips VALUE, written as KEY through APPLY."
  (office-reader-props-field
   section id label (office-reader-pdf-props--flag value)
   (lambda () (funcall apply key (office-reader-pdf-props--boolean (not value))))))

;;;; The object under the click

(defun office-reader-pdf-props--at (items page x y)
  "The first of ITEMS (plists with :page and :rect) on 1-based PAGE holding X Y."
  (cl-find-if (lambda (item)
                (and (eql (plist-get item :page) page)
                     (office-reader-pdf--rect-contains (plist-get item :rect) x y)))
              items))

(defun office-reader-pdf-props--target ()
  "What the pane describes: a plist of :kind, :data and :page (1-based)."
  (let* ((state (office-reader-pdf--state office-reader--doc))
         (content (office-reader-pdf--state-content state))
         (click (office-reader-pdf--state-click state))
         (page (1+ (office-reader-pdf--target-page))))
    (cond
     (content
      (list :kind 'content :page (plist-get content :page)
            :data (or (cl-find-if (lambda (item) (and (eql (plist-get item :page) (plist-get content :page))
                                                      (eql (plist-get item :index) (plist-get content :index))))
                                  (office-reader-pdf--content office-reader--doc))
                      content)))
     (click
      (pcase-let ((`(,_ ,x ,y) click))
        (if-let* ((field (office-reader-pdf-props--at
                          (plist-get (office-reader-pdf-props--call "form_fields") :fields) page x y)))
            (list :kind 'field :page page :data field)
          (if-let* ((comment (office-reader-pdf-props--at
                              (plist-get (office-reader-pdf-props--call "comment_list") :comments) page x y)))
              (list :kind 'comment :page page :data comment)
            (if-let* ((link (office-reader-pdf-props--at
                             (plist-get (office-reader-pdf-props--call "link_list") :links) page x y)))
                (list :kind 'link :page page :data link)
              (list :kind 'page :page page))))))
     (t (list :kind 'page :page page)))))

;;;; Fields by section

(defun office-reader-pdf-props--comment-fields (comment)
  "Fields of the COMMENT (annotation) plist from `comment_list'."
  (let* ((id (plist-get comment :id))
         (edit (lambda (key value)
                 (office-reader-pdf-props--exec "comment_edit" (list :id id key value))))
         (status (downcase (or (plist-get comment :status) "none"))))
    (list
     (office-reader-props-field "Annotation" "ann-type" "Type" (plist-get comment :type))
     (office-reader-props-field "Annotation" "ann-author" "Author" (plist-get comment :author))
     (office-reader-props-field "Annotation" "ann-modified" "Modified" (plist-get comment :modified))
     (office-reader-pdf-props--text-field "Annotation" "ann-contents" "Contents"
                                          (plist-get comment :contents) edit :contents)
     (office-reader-pdf-props--text-field "Annotation" "ann-color" "Colour"
                                          (plist-get comment :color) edit :color)
     (office-reader-pdf-props--text-field "Annotation" "ann-opacity" "Opacity (0-1)"
                                          (plist-get comment :opacity) edit :opacity 'number)
     (office-reader-pdf-props--text-field "Annotation" "ann-fill" "Fill colour" nil edit :fill)
     (office-reader-pdf-props--text-field "Annotation" "ann-width" "Line width (pt)" nil edit :width 'number)
     (office-reader-props-field
      "Annotation" "ann-rect" "Rectangle" (office-reader-pdf-props--rect-string (plist-get comment :rect))
      (lambda ()
        (funcall edit :rect (office-reader-pdf-props--read-rect "Rectangle" (plist-get comment :rect)))))
     (office-reader-props-field
      "Annotation" "ann-status" "Review status" status
      (lambda ()
        (office-reader-pdf-props--exec
         "comment_set_status"
         (list :id id :status (office-reader-props-prompt "Review status" status 'choice
                                                          office-reader-pdf-props--statuses)))))
     (office-reader-props-field
      "Annotation" "ann-locked" "Locked" (office-reader-pdf-props--flag (plist-get comment :locked))
      (lambda ()
        (office-reader-pdf-props--exec
         "comment_lock" (list :id id :locked (office-reader-pdf-props--boolean (not (plist-get comment :locked)))))))
     (office-reader-props-field
      "Annotation" "ann-marked" "Checkmark" (office-reader-pdf-props--flag (plist-get comment :marked))
      (lambda ()
        (office-reader-pdf-props--exec
         "comment_mark" (list :id id :marked (office-reader-pdf-props--boolean (not (plist-get comment :marked)))))))
     (office-reader-props-field "Annotation" "ann-replies" "Replies" (length (plist-get comment :replies))))))

(defun office-reader-pdf-props--content-fields (item)
  "Fields of the added text or image ITEM from `content_list'."
  (let* ((update (lambda (key value) (office-reader-pdf--update-content item key value)))
         (textp (equal (plist-get item :type) "text")))
    (append
     (list (office-reader-props-field "Added item" "content-type" "Type" (plist-get item :type)))
     (and textp
          (list
           (office-reader-pdf-props--text-field "Added item" "content-text" "Text" (plist-get item :text) update :text)
           (office-reader-pdf-props--text-field "Added item" "content-font" "Font" (plist-get item :font)
                                                (lambda (key value) (funcall update key (downcase value)))
                                                :font 'choice '("helvetica" "times" "courier"))
           (office-reader-pdf-props--text-field "Added item" "content-size" "Size (pt)" (plist-get item :size)
                                                update :size 'number)
           (office-reader-pdf-props--toggle "Added item" "content-bold" "Bold" (plist-get item :bold) update :bold)
           (office-reader-pdf-props--toggle "Added item" "content-italic" "Italic" (plist-get item :italic)
                                            update :italic)
           (office-reader-pdf-props--text-field "Added item" "content-color" "Colour" nil update :color)))
     (list
      (office-reader-props-field
       "Added item" "content-rect" "Rectangle" (office-reader-pdf-props--rect-string (plist-get item :rect))
       (lambda ()
         (funcall update :rect (office-reader-pdf-props--read-rect "Rectangle" (plist-get item :rect))))))
     (and (not textp)
          (list
           (office-reader-props-field
            "Added item" "content-rotate" "Rotation (degrees)" nil
            (lambda ()
              (funcall update :rotate
                       (string-to-number (office-reader-props-prompt "Rotation (degrees)" nil 'choice
                                                                     '("0" "90" "180" "270")))))))))))

(defun office-reader-pdf-props--field-fields (field)
  "Fields of the form FIELD plist from `form_fields'."
  (let* ((name (plist-get field :name))
         (type (plist-get field :type))
         (props (lambda (key value)
                  (office-reader-pdf-props--exec "form_set_props" (list :field name key value))))
         (value (plist-get field :value))
         (options (mapcar (lambda (option) (plist-get option :value)) (plist-get field :options))))
    (append
     (list
      (office-reader-pdf-props--text-field "Form field" "form-name" "Name" name props :name)
      (office-reader-props-field "Form field" "form-type" "Type" type))
     (list
      (if (equal type "checkbox")
          (office-reader-props-field
           "Form field" "form-value" "Checked" (office-reader-pdf-props--flag value)
           (lambda ()
             (office-reader-pdf-props--exec
              "form_fill" (list :values (list (intern (concat ":" name))
                                              (office-reader-pdf-props--boolean (not value)))))))
        (office-reader-props-field
         "Form field" "form-value" "Value" value
         (lambda ()
           (office-reader-pdf-props--exec
            "form_fill"
            (list :values (list (intern (concat ":" name))
                                (if options
                                    (office-reader-props-prompt "Value" value 'choice options)
                                  (office-reader-props-prompt "Value" value))))))))
      (office-reader-pdf-props--toggle "Form field" "form-required" "Required" (plist-get field :required)
                                       props :required)
      (office-reader-pdf-props--toggle "Form field" "form-readonly" "Read only" (plist-get field :read_only)
                                       props :read_only))
     (and (equal type "text")
          (list (office-reader-pdf-props--toggle "Form field" "form-multiline" "Multi-line"
                                                 (plist-get field :multiline) props :multiline)
                (office-reader-pdf-props--text-field "Form field" "form-maxlen" "Maximum length" nil
                                                     props :max_length 'number)))
     (and options
          (list (office-reader-props-field
                 "Form field" "form-options" "Options" options
                 (lambda ()
                   (funcall props :options
                            (vconcat (split-string (read-string "Options (comma separated): "
                                                                (string-join options ","))
                                                   "," t "[ \t]+")))))))
     (list
      (office-reader-pdf-props--text-field "Form field" "form-tooltip" "Tooltip" nil props :tooltip)
      (office-reader-props-field
       "Form field" "form-rect" "Rectangle" (office-reader-pdf-props--rect-string (plist-get field :rect))
       (lambda ()
         (funcall props :rect (office-reader-pdf-props--read-rect "Rectangle" (plist-get field :rect)))))
      (office-reader-props-field
       "Form field" "form-rotation" "Rotation (degrees)" (plist-get field :rotation)
       (lambda ()
         (funcall props :rotation
                  (string-to-number (office-reader-props-prompt "Rotation (degrees)" (plist-get field :rotation)
                                                                'choice '("0" "90" "180" "270"))))))))))

(defun office-reader-pdf-props--link-fields (link)
  "Fields of the LINK plist from `link_list'."
  (let ((edit (lambda (key value)
                (office-reader-pdf-props--exec
                 "link_edit" (list :page (plist-get link :page) :index (plist-get link :index) key value))))
        (target (or (plist-get link :url)
                    (and (plist-get link :to_page) (format "page %s" (plist-get link :to_page))))))
    (list
     (office-reader-props-field
      "Link" "link-target" "Target" target
      (lambda ()
        (let ((answer (read-string "Target (a URL, or a page number): "
                                   (or (plist-get link :url) (format "%s" (plist-get link :to_page))))))
          (if (string-match-p "\\`[0-9]+\\'" answer)
              (funcall edit :to_page (string-to-number answer))
            (funcall edit :url answer)))))
     (office-reader-props-field
      "Link" "link-rect" "Rectangle" (office-reader-pdf-props--rect-string (plist-get link :rect))
      (lambda ()
        (funcall edit :rect (office-reader-pdf-props--read-rect "Rectangle" (plist-get link :rect)))))
     (office-reader-pdf-props--toggle "Link" "link-visible" "Visible border" (plist-get link :visible)
                                      edit :visible))))

(defun office-reader-pdf-props--page-fields (page info)
  "Fields of 1-based PAGE from the `:pages' entry INFO of `doc_info'."
  (let ((rotation (plist-get info :rotation)))
    (list
     (office-reader-props-field "Page" "page-number" "Page" page)
     (office-reader-props-field "Page" "page-size" "Size (pt)"
                                (format "%g x %g" (plist-get info :width) (plist-get info :height)))
     (office-reader-props-field
      "Page" "page-rotation" "Rotation (degrees)" rotation
      (lambda ()
        (let ((wanted (string-to-number (office-reader-props-prompt "Rotation (degrees)" rotation 'choice
                                                                    '("0" "90" "180" "270")))))
          (unless (= wanted rotation)
            (office-reader-pdf-props--exec
             "page_rotate" (list :pages (vector page) :degrees (mod (- wanted rotation) 360)))))))
     (office-reader-props-field
      "Page" "page-label" "Page label" (plist-get info :label)
      (lambda ()
        (office-reader-pdf-props--exec
         "page_number" (list :from page :to page :style "none"
                             :prefix (read-string "Page label: " (plist-get info :label)))))))))

(defun office-reader-pdf-props--document-fields (info view)
  "Fields of the document from `doc_info' INFO and the initial VIEW plist."
  (append
   (cl-loop for (id label key name) in '(("doc-title" "Title" :title "Title")
                                         ("doc-author" "Author" :author "Author")
                                         ("doc-subject" "Subject" :subject "Subject")
                                         ("doc-keywords" "Keywords" :keywords "Keywords")
                                         ("doc-creator" "Creator" :creator "Creator")
                                         ("doc-producer" "Producer" :producer "Producer"))
            collect (let ((name name))
                      (office-reader-pdf-props--text-field
                       "Document" id label (plist-get info key)
                       (lambda (_key value)
                         (office-reader-pdf-props--exec "doc_set_info" (list :key name :value value)))
                       key)))
   (list
    (office-reader-pdf-props--text-field
     "Document" "doc-language" "Language" (plist-get view :language)
     (lambda (_key value)
       (office-reader-pdf-props--exec "doc_initial_view" (list :language value)))
     :language)
    (office-reader-props-field "Document" "doc-pages" "Pages" (length (plist-get info :pages)))
    (office-reader-props-field "Document" "doc-version" "PDF version" (plist-get info :pdf_version))
    (office-reader-props-field "Document" "doc-tagged" "Tagged" (office-reader-pdf-props--flag (plist-get info :tagged)))
    (office-reader-props-field "Document" "doc-size" "File size (bytes)" (plist-get info :file_size)))))

(defun office-reader-pdf-props-fields ()
  "All fields of the properties pane for the object under the click."
  (let* ((target (office-reader-pdf-props--target))
         (info (office-reader-pdf-props--call "doc_info"))
         (page (plist-get target :page))
         (view (plist-get (office-reader-pdf-props--call "doc_initial_view") :initial_view)))
    (append
     (pcase (plist-get target :kind)
       ('content (office-reader-pdf-props--content-fields (plist-get target :data)))
       ('field (office-reader-pdf-props--field-fields (plist-get target :data)))
       ('comment (office-reader-pdf-props--comment-fields (plist-get target :data)))
       ('link (office-reader-pdf-props--link-fields (plist-get target :data))))
     (when-let* ((page-info (nth (1- page) (plist-get info :pages))))
       (office-reader-pdf-props--page-fields page page-info))
     (office-reader-pdf-props--document-fields info view))))

(defun office-reader-pdf-props-signature ()
  "A value that changes when the click, page or document changes."
  (let ((state (office-reader-pdf--state office-reader--doc)))
    (list (office-reader-pdf--state-click state)
          (office-reader-pdf--state-content state)
          (office-reader-current-page)
          (length (office-reader-backend-undo-history 'pdf office-reader--doc))
          (length (office-reader-pdf--state-redo state)))))

(office-reader-props-register 'pdf #'office-reader-pdf-props-fields #'office-reader-pdf-props-signature)

(defun office-reader-pdf-properties-pane ()
  "Show or hide the properties pane of the annotation, field, link, page or document."
  (interactive)
  (office-reader-props-toggle))

;;;; Mode line language

(defun office-reader-pdf-set-language ()
  "Set the document language (/Lang) from a prompt."
  (interactive)
  (office-reader--require-editing)
  (let ((current (plist-get (plist-get (office-reader-pdf-props--call "doc_initial_view") :initial_view)
                            :language)))
    (office-reader-execute "doc_initial_view"
                           (list :language (read-string "Document language (BCP 47): " current)))))

(cl-defmethod office-reader-backend-status ((_ (eql pdf)) _doc)
  (when-let* ((language (plist-get (plist-get (office-reader-pdf-props--call "doc_initial_view")
                                              :initial_view)
                                   :language)))
    (office-reader-status-button language "mouse-1: set the document language"
                                 #'office-reader-pdf-set-language)))

(provide 'office-reader-pdf-props)
;;; office-reader-pdf-props.el ends here
