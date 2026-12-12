;;; office-reader-hwp-props.el --- Properties pane of the HWP workspace  -*- lexical-binding: t; -*-

;; The pane lists the character, paragraph, cell, object, page and document
;; properties at the caret (the engine's "properties" query) and applies a
;; change through the engine command that owns it (format:char-shape,
;; format:para-shape, table:cell-props, format:object-properties,
;; page:setup, page:col-settings), so every change is one undo step.
;; The summary information (title, author ...) is shown but not editable:
;; the engine has no writer for it.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'office-reader-core)
(require 'office-reader-props)
(require 'office-reader-hwp)

(defconst office-reader-hwp-props--scripts
  '("Korean" "Latin" "Hanja" "Japanese" "Other" "Symbol" "User")
  "Font slots (languages) of a character shape, in engine order.")

(defconst office-reader-hwp-props--wraps
  '("Square" "Tight" "Through" "TopAndBottom" "BehindText" "InFrontOfText")
  "Text wrapping modes of an object.")

(defconst office-reader-hwp-props--horizontal-bases '("Paper" "Page" "Column" "Para")
  "What an object's horizontal position is measured from.")

(defconst office-reader-hwp-props--vertical-bases '("Paper" "Page" "Para")
  "What an object's vertical position is measured from.")

(defun office-reader-hwp-props--mm (units)
  "Millimetres, to a tenth, of HWPUNIT UNITS."
  (and (numberp units)
       (/ (round (* 10 (/ units office-reader-hwp--hu-per-mm))) 10.0)))

(defun office-reader-hwp-props--hu (mm)
  "HWPUNIT of MM millimetres."
  (office-reader-hwp--mm (number-to-string mm)))

(defun office-reader-hwp-props--point (units)
  "Points of HWPUNIT UNITS (100 to a point), to a tenth."
  (and (numberp units) (/ (round (/ units 10.0)) 10.0)))

(defun office-reader-hwp-props--flag (value)
  "VALUE of a parsed boolean as t or `:no'."
  (if (eq value t) t :no))

(defun office-reader-hwp-props--json-flag (flag)
  "FLAG as the engine's boolean."
  (if flag t :false))

(defun office-reader-hwp-props--chars (properties)
  "Apply character PROPERTIES to the selection."
  (unless (office-reader-hwp--selection-p)
    (user-error "Select the text to format first"))
  (office-reader-execute "format:char-shape" (list :properties properties)))

(defun office-reader-hwp-props--paragraph (properties)
  "Apply paragraph PROPERTIES to the paragraphs at the caret."
  (office-reader-execute "format:para-shape" (list :properties properties)))

(defun office-reader-hwp-props--cell (properties)
  "Apply cell PROPERTIES to the cell at the caret."
  (office-reader-execute "table:cell-props" (list :properties properties)))

(defun office-reader-hwp-props--object (properties)
  "Apply object PROPERTIES to the selected object."
  (office-reader-execute "format:object-properties" (list :properties properties)))

(defun office-reader-hwp-props--page (settings)
  "Apply page SETTINGS to the section at the caret."
  (office-reader-execute "page:setup" (list :settings settings)))

(cl-defun office-reader-hwp-props--value
    (section id label shown apply key &key kind choices (to-engine #'identity))
  "A field of SECTION that shows SHOWN and writes KEY through APPLY.
APPLY takes the property plist.  KIND and CHOICES are for the prompt, and
TO-ENGINE turns the answer into the engine's unit."
  (office-reader-props-field
   section id label shown
   (lambda ()
     (funcall apply (list key (funcall to-engine
                                       (office-reader-props-prompt label shown kind choices)))))))

(defun office-reader-hwp-props--toggle (section id label value apply key)
  "A yes/no field that flips KEY of VALUE through APPLY."
  (office-reader-props-field
   section id label (office-reader-hwp-props--flag value)
   (lambda ()
     (funcall apply (list key (office-reader-hwp-props--json-flag (not (eq value t))))))))

(defun office-reader-hwp-props--colour (section id label value apply key)
  "A colour field of SECTION showing VALUE, written as KEY through APPLY."
  (office-reader-hwp-props--value
   section id label value apply key
   :to-engine #'office-reader-hwp--color))

;;;; Fields by section

(defun office-reader-hwp-props--character-fields (char)
  "Character fields of the shape CHAR (a plist from the engine)."
  (let* ((script (plist-get char :script))
         (slot (plist-get script :slot))
         (apply #'office-reader-hwp-props--chars)
         (fields nil))
    (cl-loop for name in office-reader-hwp-props--scripts
             for index from 0
             do (let ((index index))
                  (push (office-reader-props-field
                         "Character" (format "font-%d" index) (format "Font (%s)" name)
                         (nth index (plist-get char :fontFamilies))
                         (lambda ()
                           (funcall apply
                                    (list :fontNames
                                          (list (intern (format ":%d" index))
                                                (read-string (format "Font (%s): " name)
                                                             (nth index (plist-get char :fontFamilies))))))))
                        fields)))
    (setq fields (nreverse fields))
    (append
     fields
     (list
      (office-reader-hwp-props--value
       "Character" "size" "Size (pt)" (/ (plist-get char :fontSize) 100.0) apply :fontSize
       :kind 'number :to-engine (lambda (pt) (round (* 100 pt))))
      (office-reader-hwp-props--toggle "Character" "bold" "Bold" (plist-get char :bold) apply :bold)
      (office-reader-hwp-props--toggle "Character" "italic" "Italic" (plist-get char :italic) apply :italic)
      (office-reader-hwp-props--toggle "Character" "underline" "Underline"
                                       (plist-get char :underline) apply :underline)
      (office-reader-hwp-props--toggle "Character" "strike" "Strikethrough"
                                       (plist-get char :strikethrough) apply :strikethrough)
      (office-reader-hwp-props--colour "Character" "color" "Colour" (plist-get char :textColor)
                                       apply :textColor)
      (office-reader-hwp-props--colour "Character" "shade" "Shading" (plist-get char :shadeColor)
                                       apply :shadeColor)
      (office-reader-hwp-props--slot-value char slot "ratio" "Width ratio (%)" :ratios apply)
      (office-reader-hwp-props--slot-value char slot "spacing" "Letter spacing (%)" :spacings apply)))))

(defun office-reader-hwp-props--slot-value (char slot id label key apply)
  "A field for the KEY array of CHAR at font SLOT, written whole through APPLY."
  (let ((values (plist-get char key)))
    (office-reader-props-field
     "Character" id label (nth slot values)
     (lambda ()
       (let ((copy (vconcat values)))
         (aset copy slot (round (office-reader-props-prompt label (nth slot values) 'number)))
         (funcall apply (list key copy)))))))

(defun office-reader-hwp-props--list-field (para)
  "The numbering or bullet field of the paragraph shape PARA."
  (let ((head (plist-get para :headType)))
    (office-reader-props-field
     "Paragraph" "list" "Numbering / bullet" head
     (lambda ()
       (let ((wanted (office-reader-props-prompt "Numbering / bullet" head 'choice
                                                 '("None" "Number" "Bullet"))))
         (unless (equal wanted head)
           (when (equal head "Outline")
             (user-error "The outline level of a paragraph comes from its style"))
           (when (equal head "Number") (office-reader-execute "format:toggle-numbering"))
           (when (equal head "Bullet") (office-reader-execute "format:toggle-bullet"))
           (pcase wanted
             ("Number" (office-reader-execute "format:toggle-numbering"))
             ("Bullet" (office-reader-execute "format:toggle-bullet")))))))))

(defun office-reader-hwp-props--paragraph-fields (para)
  "Paragraph fields of the shape PARA."
  (let ((apply #'office-reader-hwp-props--paragraph))
    (list
     (office-reader-hwp-props--value
      "Paragraph" "align" "Alignment" (plist-get para :alignment) apply :alignment
      :kind 'choice :choices '("left" "center" "right" "justify" "distribute" "split"))
     (office-reader-hwp-props--value
      "Paragraph" "line-spacing" (format "Line spacing (%s)"
                                         (if (equal (plist-get para :lineSpacingType) "Percent") "%" "pt"))
      (plist-get para :lineSpacing) apply :lineSpacing
      :kind 'number :to-engine #'round)
     (office-reader-hwp-props--point-field para "indent" "First line indent (pt)" :indentRaw :indent apply)
     (office-reader-hwp-props--point-field para "margin-left" "Left margin (pt)" :marginLeftRaw :marginLeft apply)
     (office-reader-hwp-props--point-field para "margin-right" "Right margin (pt)" :marginRightRaw :marginRight apply)
     (office-reader-hwp-props--point-field para "before" "Space before (pt)" :spacingBeforeRaw :spacingBefore apply)
     (office-reader-hwp-props--point-field para "after" "Space after (pt)" :spacingAfterRaw :spacingAfter apply)
     (office-reader-hwp-props--list-field para)
     (office-reader-hwp-props--toggle "Paragraph" "keep-next" "Keep with next"
                                      (plist-get para :keepWithNext) apply :keepWithNext)
     (office-reader-hwp-props--toggle "Paragraph" "keep-lines" "Keep lines together"
                                      (plist-get para :keepLines) apply :keepLines)
     (office-reader-hwp-props--toggle "Paragraph" "page-break" "Page break before"
                                      (plist-get para :pageBreakBefore) apply :pageBreakBefore))))

(defun office-reader-hwp-props--point-field (para id label raw key apply)
  "A paragraph field of ID showing the HWPUNIT RAW of PARA in points, written as KEY."
  (office-reader-hwp-props--value
   "Paragraph" id label (office-reader-hwp-props--point (plist-get para raw)) apply key
   :kind 'number :to-engine (lambda (pt) (round (* 100 pt)))))

(defun office-reader-hwp-props--border-field (cell id label key)
  "A field for the border KEY of CELL, edited as line type, width and colour."
  (let ((border (plist-get cell key)))
    (office-reader-props-field
     "Cell" id label
     (format "type %s, width %s, %s" (plist-get border :type) (plist-get border :width)
             (plist-get border :color))
     (lambda ()
       (office-reader-execute
        "table:border-each"
        (list :properties
              (list key (list :type (round (read-number "Line type (0 none, 1 solid, 2 dashed, 3 dotted): "
                                                        (or (plist-get border :type) 1)))
                              :width (round (read-number "Line width (0 thin .. 15 thick): "
                                                         (or (plist-get border :width) 1)))
                              :color (office-reader-hwp--color
                                      (read-string "Line colour: " (plist-get border :color)))))))))))

(defun office-reader-hwp-props--mm-field (section id label units apply key)
  "A field of SECTION showing UNITS (HWPUNIT) in millimetres, written as KEY."
  (office-reader-hwp-props--value
   section id label (office-reader-hwp-props--mm units) apply key
   :kind 'number :to-engine #'office-reader-hwp-props--hu))

(defun office-reader-hwp-props--cell-fields (cell table)
  "Cell fields of CELL and read-only table fields of TABLE."
  (let ((apply #'office-reader-hwp-props--cell))
    (append
     (list
      (office-reader-hwp-props--mm-field "Cell" "cell-width" "Width (mm)" (plist-get cell :width) apply :width)
      (office-reader-hwp-props--mm-field "Cell" "cell-height" "Height (mm)" (plist-get cell :height) apply :height)
      (office-reader-props-field
       "Cell" "cell-valign" "Vertical alignment"
       (nth (or (plist-get cell :verticalAlign) 0) '("top" "middle" "bottom"))
       (lambda ()
         (funcall apply
                  (list :verticalAlign
                        (cl-position (office-reader-props-prompt
                                      "Vertical alignment" nil 'choice '("top" "middle" "bottom"))
                                     '("top" "middle" "bottom") :test #'equal)))))
      (office-reader-hwp-props--mm-field "Cell" "pad-left" "Left margin (mm)" (plist-get cell :paddingLeft) apply :paddingLeft)
      (office-reader-hwp-props--mm-field "Cell" "pad-right" "Right margin (mm)" (plist-get cell :paddingRight) apply :paddingRight)
      (office-reader-hwp-props--mm-field "Cell" "pad-top" "Top margin (mm)" (plist-get cell :paddingTop) apply :paddingTop)
      (office-reader-hwp-props--mm-field "Cell" "pad-bottom" "Bottom margin (mm)" (plist-get cell :paddingBottom) apply :paddingBottom)
      (office-reader-props-field
       "Cell" "cell-fill" "Background" (if (equal (plist-get cell :fillType) "none") "none" (plist-get cell :fillColor))
       (lambda ()
         (office-reader-execute
          "table:border-each"
          (list :properties
                (list :fillType "solid"
                      :fillColor (office-reader-hwp--color
                                  (read-string "Background colour: " (plist-get cell :fillColor))))))))
      (office-reader-hwp-props--border-field cell "border-left" "Border left" :borderLeft)
      (office-reader-hwp-props--border-field cell "border-right" "Border right" :borderRight)
      (office-reader-hwp-props--border-field cell "border-top" "Border top" :borderTop)
      (office-reader-hwp-props--border-field cell "border-bottom" "Border bottom" :borderBottom))
     (list
      (office-reader-props-field "Table" "table-width" "Width (mm)"
                                 (office-reader-hwp-props--mm (plist-get table :tableWidth)))
      (office-reader-props-field "Table" "table-height" "Height (mm)"
                                 (office-reader-hwp-props--mm (plist-get table :tableHeight)))
      (office-reader-props-field "Table" "table-wrap" "Text wrap" (plist-get table :textWrap))
      (office-reader-props-field "Table" "table-inline" "Treated as a character"
                                 (office-reader-hwp-props--flag (plist-get table :treatAsChar)))))))

(defun office-reader-hwp-props--object-fields (object)
  "Object fields of the selected OBJECT (a plist from the engine)."
  (let ((apply #'office-reader-hwp-props--object))
    (list
     (office-reader-props-field "Object" "object-kind" "Kind" (plist-get object :kind))
     (office-reader-hwp-props--mm-field "Object" "object-width" "Width (mm)" (plist-get object :width) apply :width)
     (office-reader-hwp-props--mm-field "Object" "object-height" "Height (mm)" (plist-get object :height) apply :height)
     (office-reader-hwp-props--value
      "Object" "object-rotation" "Rotation (degrees)" (plist-get object :rotationAngle) apply :rotationAngle
      :kind 'number :to-engine #'round)
     (office-reader-hwp-props--value
      "Object" "object-wrap" "Text wrap" (plist-get object :textWrap) apply :textWrap
      :kind 'choice :choices office-reader-hwp-props--wraps)
     (office-reader-hwp-props--toggle "Object" "object-inline" "Treated as a character"
                                      (plist-get object :treatAsChar) apply :treatAsChar)
     (office-reader-hwp-props--value
      "Object" "object-horz-base" "Horizontal position from" (plist-get object :horzRelTo) apply :horzRelTo
      :kind 'choice :choices office-reader-hwp-props--horizontal-bases)
     (office-reader-hwp-props--mm-field "Object" "object-horz" "Horizontal offset (mm)" (plist-get object :horzOffset) apply :horzOffset)
     (office-reader-hwp-props--value
      "Object" "object-vert-base" "Vertical position from" (plist-get object :vertRelTo) apply :vertRelTo
      :kind 'choice :choices office-reader-hwp-props--vertical-bases)
     (office-reader-hwp-props--mm-field "Object" "object-vert" "Vertical offset (mm)" (plist-get object :vertOffset) apply :vertOffset)
     (office-reader-hwp-props--value
      "Object" "object-alt" "Description" (plist-get object :description) apply :description))))

(defun office-reader-hwp-props--paper (page)
  "Label of the paper size of PAGE, or \"Custom\"."
  (let ((short (min (plist-get page :width) (plist-get page :height)))
        (long (max (plist-get page :width) (plist-get page :height))))
    (or (car (cl-find-if (lambda (paper)
                           (and (< (abs (- short (nth 1 paper))) 30)
                                (< (abs (- long (nth 2 paper))) 30)))
                         (office-reader-hwp--paper-sizes)))
        "Custom")))

(defun office-reader-hwp-props--page-fields (page columns)
  "Page fields of PAGE and column fields of COLUMNS."
  (let ((apply #'office-reader-hwp-props--page)
        (landscape (eq (plist-get page :landscape) t)))
    (append
     (list
      (office-reader-props-field
       "Page" "paper" "Paper" (office-reader-hwp-props--paper page)
       (lambda ()
         (let* ((papers (office-reader-hwp--paper-sizes))
                (paper (assoc (completing-read "Paper: " (mapcar #'car papers) nil t) papers))
                (width (nth 1 paper))
                (height (nth 2 paper)))
           (funcall apply (list :width (if landscape height width)
                                :height (if landscape width height))))))
      (office-reader-props-field
       "Page" "orientation" "Orientation" (if landscape "landscape" "portrait")
       (lambda ()
         (let ((wanted (equal (completing-read "Orientation: " '("portrait" "landscape") nil t)
                              "landscape")))
           (unless (eq wanted landscape)
             (funcall apply (list :width (plist-get page :height) :height (plist-get page :width)
                                  :landscape (office-reader-hwp-props--json-flag wanted))))))))
     (cl-loop for (id label key) in '(("margin-left" "Left margin (mm)" :marginLeft)
                                      ("margin-right" "Right margin (mm)" :marginRight)
                                      ("margin-top" "Top margin (mm)" :marginTop)
                                      ("margin-bottom" "Bottom margin (mm)" :marginBottom)
                                      ("margin-header" "Header margin (mm)" :marginHeader)
                                      ("margin-footer" "Footer margin (mm)" :marginFooter)
                                      ("margin-gutter" "Gutter (mm)" :marginGutter))
              collect (office-reader-hwp-props--mm-field "Page" id label (plist-get page key) apply key))
     (list
      (office-reader-props-field
       "Page" "columns" "Columns" (plist-get columns :count)
       (lambda ()
         (office-reader-hwp-props--columns
          (round (read-number "Columns: " (plist-get columns :count)))
          (plist-get columns :spacing))))
      (office-reader-props-field
       "Page" "column-spacing" "Column spacing (mm)"
       (office-reader-hwp-props--mm (plist-get columns :spacing))
       (lambda ()
         (office-reader-hwp-props--columns
          (plist-get columns :count)
          (office-reader-hwp-props--hu
           (read-number "Column spacing (mm): "
                        (or (office-reader-hwp-props--mm (plist-get columns :spacing)) 0))))))))))

(defun office-reader-hwp-props--columns (count spacing)
  "Set the section to COUNT columns SPACING HWPUNIT apart."
  (office-reader-execute "page:col-settings" (list :count count :type 0 :spacing spacing)))

(defun office-reader-hwp-props--document-fields (document)
  "Read-only summary fields of DOCUMENT."
  (cl-loop for (id label key) in '(("title" "Title" :title) ("author" "Author" :author)
                                   ("subject" "Subject" :subject) ("keywords" "Keywords" :keywords)
                                   ("comments" "Comments" :comments) ("last-author" "Last saved by" :lastAuthor)
                                   ("format" "Format" :format) ("version" "Version" :version)
                                   ("pages" "Pages" :pageCount) ("sections" "Sections" :sectionCount))
           collect (office-reader-props-field "Document" id label (plist-get document key))))

(defun office-reader-hwp-props-fields ()
  "All fields of the properties pane for the document at the caret."
  (let* ((all (office-reader-hwp--query "properties"))
         (char (plist-get all :char))
         (para (plist-get all :para))
         (cell (plist-get all :cell))
         (object (plist-get all :object)))
    (append
     (and object (office-reader-hwp-props--object-fields object))
     (and char (office-reader-hwp-props--character-fields char))
     (and para (office-reader-hwp-props--paragraph-fields para))
     (and cell (office-reader-hwp-props--cell-fields cell (plist-get all :table)))
     (and (plist-get all :page)
          (office-reader-hwp-props--page-fields (plist-get all :page) (plist-get all :columns)))
     (office-reader-hwp-props--document-fields (plist-get all :document)))))

(defun office-reader-hwp-props-signature ()
  "A value that changes when the caret, selection, object or document changes."
  (list (plist-get office-reader--edit-state :caret)
        (plist-get office-reader--edit-state :collapsed)
        (plist-get office-reader--edit-state :modified)
        (plist-get office-reader--edit-state :canRedo)
        (length (office-reader-hwp-dyn-undo-history office-reader--doc))
        (office-reader-hwp-dyn-query office-reader--doc "selected-object")))

(office-reader-props-register 'hwp #'office-reader-hwp-props-fields #'office-reader-hwp-props-signature)

(defun office-reader-hwp-properties-pane ()
  "Show or hide the properties pane of the character, paragraph, cell or object at the caret."
  (interactive)
  (office-reader-props-toggle))

;;;; Mode line language

(defun office-reader-hwp-set-script-font ()
  "Ask for the font of the script at the caret and apply it to the selection."
  (interactive)
  (let* ((script (plist-get (office-reader-hwp--query "language") :slot))
         (name (nth script office-reader-hwp-props--scripts)))
    (office-reader-hwp-props--chars
     (list :fontNames (list (intern (format ":%d" script))
                            (read-string (format "Font (%s): " name)))))))

(cl-defmethod office-reader-backend-status ((_ (eql hwp)) doc)
  (let ((script (office-reader--parse-json (office-reader-hwp-dyn-query doc "language"))))
    (office-reader-status-button
     (format "%s %s" (plist-get script :name) (or (plist-get script :lang) ""))
     "mouse-1: set the font of this script" #'office-reader-hwp-set-script-font)))

(provide 'office-reader-hwp-props)
;;; office-reader-hwp-props.el ends here
