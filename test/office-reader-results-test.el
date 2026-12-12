;;; office-reader-results-test.el --- Dialogs and data results on real documents  -*- lexical-binding: t; -*-

;; Runs engine commands through `office-reader-run-engine-command' on the
;; grid, deck and word fixtures: parameters asked from the signature, engine
;; dialogs opened as forms (Format Cells applies and shows), spelling issues,
;; the print PDF and properties.  Module tests skip when the module is not
;; built unless OFFICE_READER_REQUIRE_MODULES lists the format.

;;; Code:

(require 'office-reader-dict-util)
(require 'ert)
(require 'cl-lib)
(require 'office-reader-grid)
(require 'office-reader-deck)
(require 'office-reader-word)
(require 'office-reader-results)

(defconst orr-test--fixtures
  (expand-file-name "fixtures/" (file-name-directory (or load-file-name buffer-file-name))))

(defun orr-test--require-module (format)
  "Load the module of FORMAT, or skip unless it is listed as required."
  (let ((ready (or (featurep (intern (format "office-reader-%s-dyn" format)))
                   (office-reader-module-path format))))
    (if (member (symbol-name format)
                (split-string (or (getenv "OFFICE_READER_REQUIRE_MODULES") "") "[ ,]+" t))
        (should ready)
      (unless ready (ert-skip (format "office-reader-%s-dyn is not built" format))))
    (office-reader-require-module format)))

(defmacro orr-test--visiting (format fixture &rest body)
  "Visit the FIXTURE of FORMAT in edit mode, run BODY, kill the buffer."
  (declare (indent 2))
  `(progn
     (orr-test--require-module ',format)
     (delete-other-windows)
     (let* ((file (let ((dir (make-temp-file "orr-test" t))
                        (name ,fixture))
                    (copy-file (expand-file-name (format "%s/%s" ',format name) orr-test--fixtures)
                               (expand-file-name name dir))
                    (expand-file-name name dir)))
            (large-file-warning-threshold nil)
            (buf (find-file file)))
       (unwind-protect
           (with-current-buffer buf
             (office-reader-toggle-read-only 1)
             ,@body)
         (when (buffer-live-p buf)
           (with-current-buffer buf (set-buffer-modified-p nil))
           (kill-buffer buf))
         (dolist (b (buffer-list))
           (when (string-prefix-p "*Office Reader" (buffer-name b)) (kill-buffer b)))
         (delete-other-windows)))))

(defun orr-test--form ()
  "The open parameter form buffer."
  (cl-find-if (lambda (b) (with-current-buffer b (derived-mode-p 'office-reader-dialog-mode)))
              (buffer-list)))

(defun orr-test--cell-style (ref)
  "The style plist of cell REF."
  (plist-get (office-reader-grid--call "cell.get" (list :cell ref)) :style))

(defun orr-test--cell-text (ref)
  "Display text of cell REF."
  (plist-get (office-reader-grid--call "cell.get" (list :cell ref)) :text))

(ert-deftest orr-format-cells-opens-a-form-and-ok-applies-it ()
  (orr-test--visiting grid "ext.xlsx"
    (office-reader-grid--select-cell 1 2)
    (should-not (plist-get (plist-get (orr-test--cell-style "C2") :font) :bold))
    (office-reader-run-engine-command 'grid "home.formatCells")
    (let ((form (orr-test--form)))
      (should form)
      (office-reader-dialog-set form "bold" "true")
      (office-reader-dialog-set form "size" "18")
      (office-reader-dialog-set form "fill" "FFCC00")
      (office-reader-dialog-set form "numFmt" "0.000")
      (office-reader-dialog-ok form))
    (should-not (orr-test--form))
    (let ((style (orr-test--cell-style "C2")))
      (should (eq (plist-get (plist-get style :font) :bold) t))
      (should (= (plist-get (plist-get style :font) :size) 18.0))
      (should (equal (plist-get style :num_fmt) "0.000")))
    (should (string-match-p "1\\.500" (orr-test--cell-text "C2")))))

(ert-deftest orr-format-cells-preview-shows-and-cancel-takes-it-back ()
  (orr-test--visiting grid "ext.xlsx"
    (office-reader-grid--select-cell 1 2)
    (office-reader-run-engine-command 'grid "home.formatCells")
    (let ((form (orr-test--form)))
      (office-reader-dialog-set form "bold" "true")
      (with-current-buffer form (office-reader-dialog-preview))
      (should (eq (plist-get (plist-get (orr-test--cell-style "C2") :font) :bold) t))
      (office-reader-dialog-cancel form))
    (should-not (plist-get (plist-get (orr-test--cell-style "C2") :font) :bold))
    (should-not (buffer-modified-p))))

(ert-deftest orr-sort-opens-a-form-seeded-with-the-range ()
  (orr-test--visiting grid "ext.xlsx"
    (office-reader-run-engine-command 'grid "data.sort")
    (let ((form (orr-test--form)))
      (should form)
      (should (string-match-p "A1:D5" (buffer-name form)))
      (office-reader-dialog-set form "column" "C")
      (office-reader-dialog-set form "order" "desc")
      (office-reader-dialog-ok form))
    (let ((column (mapcar (lambda (ref)
                            (string-to-number
                             (plist-get (office-reader-grid--call "cell.get" (list :cell ref))
                                        :input)))
                          '("C2" "C3" "C4"))))
      (should (equal column (sort (copy-sequence column) #'>))))))

(ert-deftest orr-a-required-parameter-is-asked-for-instead-of-sending-nothing ()
  (orr-test--visiting grid "ext.xlsx"
    (let (asked)
      (cl-letf (((symbol-function 'read-string)
                 (lambda (prompt &rest _) (push prompt asked) "80")))
        (office-reader-run-engine-command 'grid "home.defaultWidth"))
      (should (equal asked '("width: ")))
      (should (buffer-modified-p)))))

(ert-deftest orr-a-dialog-command-opens-the-form-of-its-signature ()
  (orr-test--visiting grid "ext.xlsx"
    (office-reader-run-engine-command 'grid "data.validation")
    (let ((form (orr-test--form)))
      (should form)
      (office-reader-dialog-set form "range" "F1:F3")
      (office-reader-dialog-set form "type" "list")
      (office-reader-dialog-set form "formula1" "yes,no")
      (office-reader-dialog-ok form))
    (should (buffer-modified-p))))

(ert-deftest orr-spelling-issues-list-jumps-to-the-cell ()
  (office-reader-test-require-dictionary 'word-list)
  (orr-test--visiting grid "ext.xlsx"
    (office-reader-run-engine-command 'grid "review.spelling")
    (let ((list-buffer (get-buffer "*Office Reader: Issues (review.spelling)*")))
      (should list-buffer)
      (with-current-buffer list-buffer
        (should (string-match-p "B1 +Qty" (buffer-string)))
        (goto-char (point-min))
        (office-reader-results-issue-visit))
      (set-buffer buf)
      (should (equal (office-reader-grid-active-ref) "B1")))))

(ert-deftest orr-a-print-result-is-written-as-a-pdf-and-offered-for-opening ()
  (orr-test--visiting grid "ext.xlsx"
    (let* ((target (expand-file-name "out.pdf" (make-temp-file "orr-pdf" t)))
           opened)
      (cl-letf (((symbol-function 'read-file-name) (lambda (&rest _) target))
                ((symbol-function 'y-or-n-p) (lambda (&rest _) t))
                ((symbol-function 'find-file) (lambda (file &rest _) (setq opened file))))
        (office-reader-execute "file.print" nil))
      (should (equal opened target))
      (should (string-prefix-p "%PDF-" (with-temp-buffer
                                         (set-buffer-multibyte nil)
                                         (insert-file-contents-literally target)
                                         (buffer-substring 1 6)))))))

(ert-deftest orr-properties-and-options-are-shown-in-a-describe-buffer ()
  (orr-test--visiting grid "ext.xlsx"
    (office-reader-run-engine-command 'grid "file.properties")
    (with-current-buffer (get-buffer "*Office Reader: file.properties*")
      (should (string-match-p "author: openpyxl" (buffer-string))))
    (set-buffer buf)
    (office-reader-run-engine-command 'grid "file.options")
    (with-current-buffer (get-buffer "*Office Reader: Options*")
      (should (string-match-p "calculation:" (buffer-string)))
      (should (string-match-p "mode: automatic" (buffer-string))))))

(ert-deftest orr-a-dialog-without-a-form-is-an-error-not-silence ()
  (orr-test--visiting grid "ext.xlsx"
    (should-error (office-reader-results--request
                   'grid "nothing.here" nil '(:kind "dialog" :id "mystery" :params nil) nil)
                  :type 'user-error)))

(ert-deftest orr-deck-font-dialog-opens-the-form-of-its-command ()
  (orr-test--visiting deck "sample.pptx"
    (office-reader-execute "slide.go" (list :index 1))
    (office-reader-execute "selection.select" (list :ids [263]))
    (office-reader-run-engine-command 'deck "format.fontDialog")
    (let ((form (orr-test--form)))
      (should form)
      (office-reader-dialog-set form "size" "30")
      (office-reader-dialog-ok form))
    (should (= 30 (plist-get (office-reader-deck--json
                              (office-reader-deck-dyn-execute office-reader--doc "format.state" "{}"))
                             :size)))))

(ert-deftest orr-deck-spelling-issues-jump-to-the-slide ()
  (office-reader-test-require-dictionary 'hunspell)
  (orr-test--visiting deck "sample.pptx"
    (office-reader-run-engine-command 'deck "review.spelling")
    (let ((list-buffer (get-buffer "*Office Reader: Issues (review.spelling)*")))
      (should list-buffer)
      (with-current-buffer list-buffer
        (should (string-match-p "DeckCraft" (buffer-string)))
        (goto-char (point-min))
        (forward-line 1)
        (office-reader-results-issue-visit))
      (set-buffer buf)
      (should (= (office-reader-current-page) 1)))))

(ert-deftest orr-word-asks-for-the-typed-fields-instead-of-raw-json ()
  (orr-test--visiting word "sample.docx"
    (let (asked)
      (cl-letf (((symbol-function 'read-string)
                 (lambda (prompt &rest _) (push prompt asked) "Hello")))
        (office-reader-run-engine-command 'word "text.insert"))
      (should (equal asked '("text: ")))
      (should (string-match-p "Hello" (office-reader-backend-text 'word office-reader--doc))))))

(ert-deftest orr-word-mode-line-shows-a-clickable-zoom-and-the-word-count ()
  (orr-test--visiting word "sample.docx"
    (office-reader--refresh-status (current-buffer))
    (let* ((line (office-reader--mode-line))
           (zoom (string-match "[0-9]+%" line)))
      (should zoom)
      (should (eq (lookup-key (get-text-property zoom 'local-map line) [mode-line mouse-1])
                  #'office-reader-zoom-set))
      (should (string-match-p "[0-9]+ words en-US" line)))))

(ert-deftest orr-zoom-set-takes-a-percentage ()
  (orr-test--visiting word "sample.docx"
    (office-reader-zoom-set 150)
    (should (= 150 (round (* 100 (office-reader-current-scale)))))
    (should-error (office-reader-zoom-set 0) :type 'user-error)))

(ert-deftest orr-deck-recovery-saves-an-edited-deck-and-lists-it ()
  (let ((office-reader-deck-recovery-directory (make-temp-file "orr-recovery" t)))
    (orr-test--visiting deck "sample.pptx"
      (office-reader-deck--autosave (current-buffer))
      (should-not (directory-files office-reader-deck-recovery-directory nil "\\`[^.]"))
      (office-reader-execute "slide.new" (list :layout "titleOnly" :title "Unsaved"))
      (office-reader-deck--autosave (current-buffer))
      (should (directory-files office-reader-deck-recovery-directory nil "\\`[^.]"))
      (should (plist-get (car (office-reader-deck--json
                               (office-reader-deck-dyn-execute office-reader--doc
                                                               "file.recovery.list" "{}")))
                         :uid))
      (should (timerp office-reader-deck--recovery-timer)))))

(defun orr-test--menu-item (format id)
  "The menu item vector of command ID of FORMAT."
  (let ((entry (cl-find id (office-reader-commands-entries format)
                        :key (lambda (e) (plist-get e :id)) :test #'equal)))
    (office-reader-commands--menu-item entry format)))

(defun orr-test--item-enabled-p (item)
  "Evaluate the :enable form of the menu ITEM."
  (eval (plist-get (append (cddr (append item nil)) nil) :enable) t))

(ert-deftest orr-menu-items-follow-the-engines-enabled-state ()
  (orr-test--visiting deck "sample.pptx"
    (office-reader-execute "slide.go" (list :index 1))
    (let ((font (orr-test--menu-item 'deck "format.fontDialog")))
      (should-not (orr-test--item-enabled-p font))
      (office-reader-execute "selection.select" (list :ids [263]))
      (should (orr-test--item-enabled-p font)))))

(ert-deftest orr-menu-toggles-show-the-engines-state ()
  (orr-test--visiting word "sample.docx"
    (office-reader-run-command "caret.docStart")
    (let ((bold (orr-test--menu-item 'word "format.bold")))
      (should (eq (plist-get (cddr (append bold nil)) :style) 'toggle))
      (should-not (eval (plist-get (cddr (append bold nil)) :selected) t))
      (office-reader-run-command "caret.wordRight")
      (office-reader-run-engine-command 'word "format.bold")
      (should (eval (plist-get (cddr (append bold nil)) :selected) t))
      (should (string-prefix-p "\u2713 " (office-reader-commands--decorate
                                          'word (cl-find "format.bold"
                                                         (office-reader-commands-entries 'word)
                                                         :key (lambda (e) (plist-get e :id))
                                                         :test #'equal)))))))

(ert-deftest orr-grid-toggle-reads-the-active-cells-style ()
  (orr-test--visiting grid "ext.xlsx"
    (office-reader-grid--select-cell 0 0)
    (should (office-reader-commands-on-p 'grid "home.bold"))
    (office-reader-grid--select-cell 1 0)
    (setq office-reader-commands--state-cache nil)
    (should-not (office-reader-commands-on-p 'grid "home.bold"))))

(ert-deftest orr-embark-labels-describe-the-object ()
  (orr-test--visiting grid "ext.xlsx"
    (office-reader-grid--select-cell 1 2)
    (should (equal (office-reader-commands-target-label) "cell C2")))
  (orr-test--visiting deck "sample.pptx"
    (office-reader-deck-goto 0)
    (should (equal (office-reader-commands-target-label) "slide 1")))
  (orr-test--visiting word "sample.docx"
    (should (string-match-p "\\`text on page 1\\'\\|\\`page 1\\'"
                            (office-reader-commands-target-label)))))

(ert-deftest orr-a-required-choice-starts-on-its-first-value ()
  (orr-test--visiting grid "ext.xlsx"
    (office-reader-run-engine-command 'grid "data.analysisToolPak")
    (let ((form (orr-test--form)))
      (should form)
      (should (equal (plist-get (office-reader-dialog-params form) :tool) "anovaSingle"))
      (office-reader-dialog-cancel form))))

(ert-deftest orr-deck-theme-fonts-dialog-edits-the-faces ()
  (orr-test--visiting deck "sample.pptx"
    (office-reader-run-engine-command 'deck "design.fonts")
    (let ((form (orr-test--form)))
      (should form)
      (should (plist-get (office-reader-dialog-params form) :major))
      (office-reader-dialog-set form "name" "Mine")
      (office-reader-dialog-set form "major" "Georgia")
      (office-reader-dialog-set form "minor" "Verdana")
      (office-reader-dialog-ok form))
    (should (buffer-modified-p))))

(ert-deftest orr-deck-theme-colors-dialog-is-seeded-with-the-theme ()
  (orr-test--visiting deck "sample.pptx"
    (office-reader-run-engine-command 'deck "design.colors")
    (let ((form (orr-test--form)))
      (should form)
      (should (string-match-p "\\`#[0-9A-Fa-f]\\{6\\}\\'"
                              (plist-get (office-reader-dialog-params form) :accent1)))
      (office-reader-dialog-set form "name" "Mine")
      (office-reader-dialog-set form "accent1" "#FF0000")
      (office-reader-dialog-ok form))
    (should (buffer-modified-p))))

(ert-deftest orr-word-font-dialog-sets-the-size-and-bold ()
  (orr-test--visiting word "sample.docx"
    (office-reader-run-command "caret.docStart")
    (office-reader-select-word)
    (office-reader-run-engine-command 'word "format.fontDialog")
    (let ((form (orr-test--form)))
      (should form)
      (office-reader-dialog-set form "size" "20")
      (office-reader-dialog-set form "bold" "true")
      (office-reader-dialog-ok form))
    (let ((state (office-reader-word--call office-reader--doc "format.state")))
      (should (= 20 (plist-get state :size)))
      (should (eq t (plist-get state :bold))))))

(ert-deftest orr-word-paragraph-dialog-sets-the-alignment ()
  (orr-test--visiting word "sample.docx"
    (office-reader-run-command "caret.docStart")
    (office-reader-run-engine-command 'word "para.dialog")
    (let ((form (orr-test--form)))
      (should form)
      (office-reader-dialog-set form "align" "center")
      (office-reader-dialog-ok form))
    (should (string-match-p "align\\|Align\\|center\\|Center"
                            (car (office-reader-backend-undo-history 'word office-reader--doc))))))

(provide 'office-reader-results-test)
;;; office-reader-results-test.el ends here
