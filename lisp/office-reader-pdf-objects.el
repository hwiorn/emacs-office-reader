;;; office-reader-pdf-objects.el --- Links, added content, form fields, measuring and preferences of the PDF reader  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Commands on the objects of a PDF page, over the engine's tools:
;; - links: a click follows a link (a page, or a URL through `browse-url'),
;;   and the link under the last click is edited or deleted;
;; - added text boxes and images: a press in edit mode selects one, a drag
;;   moves it or resizes it from its lower right corner, commands restyle,
;;   retype, rotate, duplicate and delete it;
;; - form fields: delete, duplicate and set the picture of a field;
;; - measuring: angle, radius and diameter from clicked points;
;; - accessibility, standards and clean-up tools that report or change the
;;   whole document;
;; - preferences: reading colours, JavaScript and the author of comments.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'office-reader-core)
(require 'office-reader-pdf)

;;;; Cached lists

(defun office-reader-pdf--cached (doc key function)
  "Value of FUNCTION for DOC, kept under KEY until DOC next changes."
  (let* ((images (office-reader-pdf--state-images (office-reader-pdf--state doc)))
         (hit (gethash key images 'none)))
    (if (eq hit 'none) (puthash key (funcall function) images) hit)))

;;;; Links

(defun office-reader-pdf--links (doc)
  "Every link of DOC (`link_list'), each with its 1-based `:page' and `:index'."
  (office-reader-pdf--cached
   doc 'links (lambda () (plist-get (office-reader-pdf--call doc "link_list" nil) :links))))

(defun office-reader-pdf--link-at (page x y)
  "The link covering X Y on 0-based PAGE, or nil."
  (cl-find-if (lambda (link)
                (and (= (plist-get link :page) (1+ page))
                     (office-reader-pdf--rect-contains (plist-get link :rect) x y)))
              (office-reader-pdf--links office-reader--doc)))

(defconst office-reader-pdf--plain-url-schemes '("http" "https" "mailto" "ftp")
  "URL schemes a link opens without asking.")

(defun office-reader-pdf-follow-link (link)
  "Follow LINK: go to its page, or open its URL in the browser."
  (let ((url (or (plist-get link :resolved_url) (plist-get link :url))))
    (cond
     (url
      (let ((scheme (and (string-match "\\`\\([a-zA-Z][a-zA-Z0-9+.-]*\\):" url)
                         (downcase (match-string 1 url)))))
        (when (or (member scheme office-reader-pdf--plain-url-schemes)
                  (y-or-n-p (format "Open %s? " url)))
          (browse-url url))))
     ((plist-get link :to_page) (office-reader-goto-page (plist-get link :to_page)))
     (t (user-error "This link cannot be followed here")))))

(defun office-reader-pdf--follow-link-at (hit)
  "Follow the link at HIT, (PAGE X Y); non-nil when there was one."
  (when-let* ((link (office-reader-pdf--link-at (nth 0 hit) (nth 1 hit) (nth 2 hit))))
    (office-reader-pdf-follow-link link)
    t))

(defun office-reader-pdf--link-label (link)
  "Completion text of LINK."
  (format "p.%d  %s" (plist-get link :page)
          (or (plist-get link :url) (format "page %s" (plist-get link :to_page)))))

(defun office-reader-pdf-links ()
  "Choose a link of the page shown and follow it."
  (interactive)
  (office-reader--require-doc)
  (let* ((page (1+ (office-reader-current-page)))
         (links (cl-remove-if-not (lambda (l) (= (plist-get l :page) page))
                                  (office-reader-pdf--links office-reader--doc)))
         (choices (mapcar (lambda (l) (cons (office-reader-pdf--link-label l) l)) links)))
    (unless choices (user-error "No links on this page"))
    (office-reader-pdf-follow-link
     (cdr (assoc (completing-read "Follow link: " choices nil t) choices)))))

(defun office-reader-pdf--link-at-click ()
  "The link under the last click, or signal."
  (pcase (office-reader-pdf--state-click (office-reader-pdf--state office-reader--doc))
    (`(,page ,x ,y) (or (office-reader-pdf--link-at page x y)
                        (user-error "Click on a link first")))
    (_ (user-error "Click on a link first"))))

(defun office-reader-pdf-link-edit (target)
  "Point the link under the last click at TARGET: a page number, or a URL."
  (interactive (list (read-string "Link goes to (page number or URL): ")))
  (office-reader--require-editing)
  (let ((link (office-reader-pdf--link-at-click)))
    (office-reader-execute
     "link_edit" (append (list :page (plist-get link :page) :index (plist-get link :index))
                         (if (string-match-p "\\`[0-9]+\\'" target)
                             (list :to_page (string-to-number target))
                           (list :url target))))))

(defun office-reader-pdf-link-delete ()
  "Delete the link under the last click."
  (interactive)
  (office-reader--require-editing)
  (let ((link (office-reader-pdf--link-at-click)))
    (office-reader-execute "link_delete" (list :page (plist-get link :page)
                                               :index (plist-get link :index)))))

;;;; Added text boxes and images

(defun office-reader-pdf--content (doc)
  "Text and images added to DOC (`content_list'), each with 1-based `:page' and `:index'."
  (office-reader-pdf--cached
   doc 'content (lambda () (plist-get (office-reader-pdf--call doc "content_list" nil) :items))))

(defun office-reader-pdf--content-at (page x y)
  "The added item topmost at X Y on 0-based PAGE, or nil."
  (car (last (cl-remove-if-not
              (lambda (item)
                (and (= (plist-get item :page) (1+ page))
                     (office-reader-pdf--rect-contains (plist-get item :rect) x y)))
              (office-reader-pdf--content office-reader--doc)))))

(defun office-reader-pdf--select-content (page index)
  "Select the added item INDEX of 1-based PAGE; nil clears the selection."
  (let ((state (office-reader-pdf--state office-reader--doc)))
    (setf (office-reader-pdf--state-content state)
          (cl-find-if (lambda (item) (and (eql (plist-get item :page) page)
                                          (eql (plist-get item :index) index)))
                      (office-reader-pdf--content office-reader--doc))
          (office-reader-pdf--state-selection state) nil)
    (office-reader--apply-result (office-reader-pdf--state-plist office-reader--doc))))

(defun office-reader-pdf--selected-content ()
  "The selected added item, or signal."
  (or (office-reader-pdf--state-content (office-reader-pdf--state office-reader--doc))
      (user-error "Select an added text or image first (click it in edit mode)")))

(defun office-reader-pdf--update-content (item &rest params)
  "Run `content_update' with PARAMS on ITEM and keep it selected."
  (office-reader-execute "content_update"
                         (append (list :page (plist-get item :page) :index (plist-get item :index))
                                 params))
  (office-reader-pdf--select-content (plist-get item :page) (plist-get item :index)))

(defun office-reader-pdf--near-corner-p (rect x y)
  "Non-nil when X Y lies within 8 points of the lower right corner of RECT."
  (pcase-let ((`(,_x0 ,_y0 ,x1 ,y1) rect))
    (and (< (abs (- x x1)) 8) (< (abs (- y y1)) 8))))

(defun office-reader-pdf--content-press (hit item)
  "Select ITEM, pressed at HIT (PAGE X Y), then move it or resize it with the drag."
  (pcase-let* ((`(,page ,x ,y) hit)
               (state (office-reader-pdf--state office-reader--doc))
               (rect (plist-get item :rect))
               (resize (office-reader-pdf--near-corner-p rect x y)))
    (setf (office-reader-pdf--state-click state) (list page x y)
          (office-reader-pdf--state-drag state) (list (cons x y)))
    (office-reader-pdf--select-content (plist-get item :page) (plist-get item :index))
    (when-let* ((end (office-reader-pdf--track-drag page)))
      (pcase-let ((`(,x0 ,y0 ,x1 ,y1) rect)
                  (dx (- (car end) x)) (dy (- (cdr end) y)))
        (when (> (max (abs dx) (abs dy)) 2)
          (office-reader-pdf--update-content
           item :rect (if resize
                          (vector x0 y0 (max (+ x0 5) (+ x1 dx)) (max (+ y0 5) (+ y1 dy)))
                        (vector (+ x0 dx) (+ y0 dy) (+ x1 dx) (+ y1 dy)))))))))

(defun office-reader-pdf-content-delete ()
  "Delete the selected added text or image."
  (interactive)
  (office-reader--require-editing)
  (let ((item (office-reader-pdf--selected-content)))
    (office-reader-execute "content_delete" (list :page (plist-get item :page)
                                                  :index (plist-get item :index)))))

(defun office-reader-pdf-content-move (dx dy)
  "Move the selected added item DX points right and DY points down."
  (interactive (list (read-number "Move right by (points): " 0)
                     (read-number "Move down by (points): " 0)))
  (office-reader--require-editing)
  (pcase-let* ((item (office-reader-pdf--selected-content))
               (`(,x0 ,y0 ,x1 ,y1) (plist-get item :rect)))
    (office-reader-pdf--update-content
     item :rect (vector (+ x0 dx) (+ y0 dy) (+ x1 dx) (+ y1 dy)))))

(defun office-reader-pdf-content-retype (text)
  "Replace the text of the selected added text box with TEXT."
  (interactive (list (read-string "Text: " (plist-get (office-reader-pdf--selected-content) :text))))
  (office-reader--require-editing)
  (office-reader-pdf--update-content (office-reader-pdf--selected-content) :text text))

(defun office-reader-pdf-content-style (property value)
  "Set the style PROPERTY of the selected added text to VALUE.
PROPERTY is size, font, bold, italic, color or align."
  (interactive
   (let* ((property (completing-read "Style: " '("size" "font" "bold" "italic" "color" "align") nil t))
          (schema (plist-get (plist-get (plist-get (office-reader-pdf--tool "content_update")
                                                   :input_schema)
                                        :properties)
                             (intern (concat ":" property)))))
     (list property
           (pcase property
             ("size" (read-number "Size in points: "))
             ((or "bold" "italic") (y-or-n-p (format "%s? " (capitalize property))))
             ("color" (let ((rgb (color-name-to-rgb (read-color "Colour: "))))
                        (apply #'format "#%02x%02x%02x" (mapcar (lambda (v) (round (* 255 v))) rgb))))
             (_ (completing-read (format "%s: " (capitalize property)) (plist-get schema :enum) nil t))))))
  (office-reader--require-editing)
  (office-reader-pdf--update-content
   (office-reader-pdf--selected-content)
   (intern (concat ":" property))
   (cond ((not (member property '("bold" "italic"))) value) (value t) (t :false))))

(defun office-reader-pdf-content-rotate (degrees)
  "Turn the selected added image DEGREES (a multiple of 90) counter-clockwise."
  (interactive (list (read-number "Turn counter-clockwise by (degrees): " 90)))
  (office-reader--require-editing)
  (office-reader-pdf--update-content (office-reader-pdf--selected-content)
                                    :rotate (truncate degrees)))

(defun office-reader-pdf-content-duplicate ()
  "Copy the selected added item, offset a little, on the same page."
  (interactive)
  (office-reader--require-editing)
  (let ((item (office-reader-pdf--selected-content)))
    (office-reader-execute "content_copy" (list :page (plist-get item :page)
                                                :index (plist-get item :index)))
    (office-reader-pdf--select-content (plist-get item :page) (plist-get item :index))))

;;;; Form fields

(defun office-reader-pdf--form-field-name (prompt)
  "Name of the form field under the last click, else one chosen with PROMPT."
  (let ((click (office-reader-pdf--state-click (office-reader-pdf--state office-reader--doc))))
    (or (and click (plist-get (office-reader-pdf--field-at (nth 0 click) (nth 1 click) (nth 2 click))
                              :name))
        (let ((names (mapcar (lambda (f) (plist-get f :name))
                             (plist-get (office-reader-pdf--call office-reader--doc "form_fields" nil)
                                        :fields))))
          (unless names (user-error "No form fields in this document"))
          (completing-read prompt names nil t)))))

(defun office-reader-pdf-form-field-delete (name)
  "Delete the form field NAME (default: the one under the last click)."
  (interactive (list (office-reader-pdf--form-field-name "Delete field: ")))
  (office-reader--require-editing)
  (office-reader-execute "form_delete_field" (list :field name)))

(defun office-reader-pdf-form-field-duplicate (name)
  "Copy the form field NAME 20 points right and down on the page shown."
  (interactive (list (office-reader-pdf--form-field-name "Duplicate field: ")))
  (office-reader--require-editing)
  (office-reader-execute "form_copy_field" (list :field name :page (office-reader-pdf--page-arg)
                                                 :dx 20 :dy 20)))

(defun office-reader-pdf-form-field-image (name file)
  "Show the picture FILE in the image field NAME."
  (interactive (list (office-reader-pdf--form-field-name "Image field: ")
                     (expand-file-name (read-file-name "Picture: " nil nil t))))
  (office-reader--require-editing)
  (office-reader-execute "form_set_image" (list :field name :path file)))

;;;; Measuring

(defun office-reader-pdf--pick-points (count what)
  "Wait for COUNT clicks on one page and return its 1-based number and the points.
WHAT names the measurement in the prompt."
  (let ((points nil) (page nil))
    (while (< (length points) count)
      (let ((event (read-event (format "%s: click point %d of %d"
                                       what (1+ (length points)) count))))
        (cond ((memq event '(?\C-g escape)) (keyboard-quit))
              ((eq (car-safe event) 'down-mouse-1)
               (when-let* ((hit (office-reader-pdf--locate event page)))
                 (setq page (nth 0 hit))
                 (push (vector (nth 1 hit) (nth 2 hit)) points))))))
    (cons (1+ page) (apply #'vector (nreverse points)))))

(defun office-reader-pdf--measure (tool count what)
  "Pick COUNT points and run measurement TOOL on them."
  (office-reader--require-editing)
  (pcase-let ((`(,page . ,points) (office-reader-pdf--pick-points count what)))
    (office-reader-execute tool (list :page page :points points))))

(defun office-reader-pdf-measure-angle ()
  "Measure an angle: click one arm end, the apex, then the other arm end."
  (interactive)
  (office-reader-pdf--measure "measure_angle" 3 "Angle"))

(defun office-reader-pdf-measure-radius ()
  "Measure a radius from three clicks on the circle."
  (interactive)
  (office-reader-pdf--measure "measure_radius" 3 "Radius"))

(defun office-reader-pdf-measure-diameter ()
  "Measure a diameter from three clicks on the circle."
  (interactive)
  (office-reader-pdf--measure "measure_diameter" 3 "Diameter"))

(defun office-reader-pdf-measure-list ()
  "List the document's measurements with their values."
  (interactive)
  (office-reader--require-doc)
  (office-reader-execute "measure_list"))

;;;; Whole-document tools

(defmacro office-reader-pdf--define-tool-commands (&rest specs)
  "Define one command per spec (NAME TOOL DOC PARAMS-FORM) running engine TOOL.
PARAMS-FORM computes the tool's arguments when the command runs."
  (declare (indent 0))
  `(progn
     ,@(mapcar (pcase-lambda (`(,name ,tool ,doc ,params))
                 `(defun ,name ()
                    ,doc
                    (interactive)
                    (office-reader--require-doc)
                    (office-reader-execute ,tool ,params)))
               specs)))

(office-reader-pdf--define-tool-commands
  (office-reader-pdf-print-readiness "print_readiness"
   "Report image resolutions, page boxes, output intents and unembedded fonts." nil)
  (office-reader-pdf-hidden-info "doc_hidden_info"
   "Report the hidden information a clean-up would remove, by category." nil)
  (office-reader-pdf-audit-redactions "doc_audit_redactions"
   "Find text that only looks redacted: covers over text that can still be extracted." nil)
  (office-reader-pdf-ocr-words "ocr_words"
   "List the words text recognition finds on the page shown, with their confidence."
   (list :pages (vector (office-reader-pdf--page-arg))))
  (office-reader-pdf-accessibility-find-untagged "accessibility_find_untagged"
   "Find page content, annotations and form widgets that carry no tag." nil)
  (office-reader-pdf-accessibility-autotag "accessibility_autotag_apply"
   "Tag a text-only PDF: headings, paragraphs and artifacts for running text." nil)
  (office-reader-pdf-xfa-to-static "xfa_to_static"
   "Turn an XFA form into an ordinary PDF form; its scripts no longer run." nil)
  (office-reader-pdf-flatten "doc_flatten"
   "Flatten comments and form fields into the page content." nil))

(defun office-reader-pdf-accessibility-fix (rule value)
  "Apply the checker's automatic fix for RULE, with VALUE where the rule takes one.
RULE is primary-language (VALUE: a language such as en-US), title (VALUE:
the title) or tab-order."
  (interactive
   (let ((rule (completing-read "Fix: " '("primary-language" "title" "tab-order") nil t)))
     (list rule (pcase rule
                  ("primary-language" (read-string "Language (for example en-US): "))
                  ("title" (read-string "Title: "))))))
  (office-reader--require-editing)
  (office-reader-execute "accessibility_fix"
                         (append (list :rule rule) (and value (list :value value)))))

(defun office-reader-pdf-accessibility-set-alt (figure alt)
  "Give figure number FIGURE the alternate text ALT; an empty ALT clears it."
  (interactive
   (let* ((figures (plist-get (office-reader-pdf--call office-reader--doc "accessibility_figures" nil)
                              :figures))
          (choices (mapcar (lambda (f) (cons (format "%s (page %s)%s" (plist-get f :figure)
                                                     (or (plist-get f :page) "?")
                                                     (if-let* ((a (plist-get f :alt))) (format ": %s" a) ""))
                                             (plist-get f :figure)))
                           figures)))
     (unless choices (user-error "No figures in this document"))
     (list (cdr (assoc (completing-read "Figure: " choices nil t) choices))
           (read-string "Alternate text: "))))
  (office-reader--require-editing)
  (office-reader-execute "accessibility_set_alt" (list :figure figure :alt alt)))

;;;; Preferences

(defun office-reader-pdf--apply-preferences-to (doc)
  "Apply the JavaScript and reading-colour preferences to DOC."
  (office-reader-pdf--call doc "js_enabled" (list :enabled (if office-reader-pdf-javascript t :false)))
  (office-reader-pdf--call
   doc "view_reading_colors"
   (append (list :mode (symbol-name office-reader-pdf-reading-colors))
           (when (eq office-reader-pdf-reading-colors 'custom)
             (list :text office-reader-pdf-reading-text-color
                   :background office-reader-pdf-reading-background-color)))))

(defun office-reader-pdf--initial-preferences (doc)
  "Apply the preferences that differ from the engine's defaults to the new DOC."
  (when (or (not office-reader-pdf-javascript) (not (eq office-reader-pdf-reading-colors 'off)))
    (office-reader-pdf--apply-preferences-to doc)))

(defun office-reader-pdf-apply-preferences ()
  "Apply the JavaScript and reading-colour preferences to every open PDF."
  (interactive)
  (dolist (buffer (buffer-list))
    (with-current-buffer buffer
      (when (and (derived-mode-p 'office-reader-pdf-mode) office-reader--doc)
        (office-reader-pdf--apply-preferences-to office-reader--doc)
        (office-reader--apply-result (office-reader-pdf--changed office-reader--doc nil))))))

(provide 'office-reader-pdf-objects)
;;; office-reader-pdf-objects.el ends here
