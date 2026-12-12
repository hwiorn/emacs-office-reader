;;; office-reader-deck-panes-test.el --- Deck panes, views and slide show tools  -*- lexical-binding: t; -*-

;; Comment markers as hit targets, the comments, animation, selection,
;; properties and masters panes, the slide sorter, the outline, section folds,
;; hidden-slide marks, guides, the slide show tools and the presenter view,
;; driven through the deck buffer on test/fixtures/deck/sample.pptx.  They skip
;; when `office-reader-deck-dyn' is not built, unless OFFICE_READER_REQUIRE_MODULES
;; lists "deck".

(require 'ert)
(require 'cl-lib)
(require 'office-reader-deck)

(defconst ordp-test--fixtures
  (expand-file-name "fixtures/deck/" (file-name-directory (or load-file-name buffer-file-name))))

(defun ordp-test--require-module ()
  "Load the deck module, or skip unless OFFICE_READER_REQUIRE_MODULES lists deck."
  (let ((ready (or (featurep 'office-reader-deck-dyn) (office-reader-module-path 'deck))))
    (if (member "deck" (split-string (or (getenv "OFFICE_READER_REQUIRE_MODULES") "") "[ ,]+" t))
        (should ready)
      (unless ready
        (ert-skip "office-reader-deck-dyn is not built")))
    (office-reader-require-module 'deck)))

(defmacro ordp-test--editing (&rest body)
  "Open a copy of sample.pptx in edit mode, run BODY in its buffer, then clean up."
  (declare (indent 0))
  `(progn
     (ordp-test--require-module)
     (delete-other-windows)
     (let* ((dir (make-temp-file "ordp-test" t))
            (file (expand-file-name "sample.pptx" dir))
            (large-file-warning-threshold nil))
       (copy-file (expand-file-name "sample.pptx" ordp-test--fixtures) file)
       (let ((buf (find-file file)))
         (unwind-protect
             (with-current-buffer buf
               (read-only-mode -1)
               (let ((ordp-test--deck buf))
                 ,@body))
           (when (buffer-live-p buf)
             (with-current-buffer buf (set-buffer-modified-p nil))
             (kill-buffer buf))
           (delete-other-windows))))))

(defun ordp-test--marker-centre (index)
  "Reference point at the middle of the drawn marker of comment INDEX."
  (let ((b (plist-get (cl-find index office-reader-deck--decorations
                               :key (lambda (d) (plist-get d :comment)))
                      :bounds)))
    (cons (+ (plist-get b :x) (/ (plist-get b :width) 2))
          (+ (plist-get b :y) (/ (plist-get b :height) 2)))))

(defvar ordp-test--deck nil "The deck buffer of the running test.")

(defun ordp-test--pane (kind)
  "Buffer of the side pane KIND of the deck under test."
  (alist-get kind (buffer-local-value 'office-reader-deck--side-panes ordp-test--deck)))

(defmacro ordp-test--open (command)
  "Run the pane COMMAND, which selects the pane's window, and come back to the deck buffer."
  `(progn ,command (set-buffer ordp-test--deck)))

;;;; Redrawing keeps the dialog a command asked for

(ert-deftest ordp-reading-the-deck-to-redraw-keeps-the-ui-requests-of-the-command ()
  (ordp-test--editing
    (office-reader-deck-dyn-execute office-reader--doc "design.fonts" "{}")
    (office-reader-deck--redisplay)
    (office-reader-deck--exec "comment.list")
    (office-reader-deck--exec "guide.list")
    (let ((requests (office-reader-deck--json (office-reader-deck-dyn-take-ui-requests office-reader--doc))))
      (should (equal "dialog" (plist-get (car requests) :kind))))))

;;;; Comments

(ert-deftest ordp-comment-markers-are-hit-targets-with-comment-rows ()
  (ordp-test--editing
    (setq office-reader-deck--click-point (cons (* 100 office-reader-deck--px-per-pt)
                                                (* 50 office-reader-deck--px-per-pt)))
    (office-reader-deck-comment-add "Check the title")
    (let ((comments (office-reader-deck--exec "comment.list")))
      (should (= 1 (length comments)))
      (should (< (abs (- 100.0 (plist-get (car comments) :x))) 1e-6))
      (should (< (abs (- 50.0 (plist-get (car comments) :y))) 1e-6)))
    (should (= 1 (length office-reader-deck--decorations)))
    (let ((xy (ordp-test--marker-centre 0)))
      (should (eq 'comment (office-reader-deck-context-target-at xy)))
      (should (eql 0 office-reader-deck--comment-index))
      (let ((ids (mapcar (lambda (e) (plist-get e :id))
                         (office-reader-commands-context-entries 'deck 'comment))))
        (dolist (id '("comment.reply" "comment.delete" "comment.resolve" "comment.next" "comment.prev"))
          (should (member id ids))))
      (should-not (eq 'comment (office-reader-deck-context-target-at (cons 5 5)))))))

(ert-deftest ordp-comment-commands-act-on-the-pointed-comment ()
  (ordp-test--editing
    (office-reader-deck-comment-add "first")
    (office-reader-deck-comment-add "second")
    (setq office-reader-deck--comment-index 1)
    (office-reader-deck-comment-reply "agreed")
    (should (equal "agreed" (plist-get (car (plist-get (cadr (office-reader-deck--exec "comment.list"))
                                                       :replies))
                                       :text)))
    (office-reader-deck-comment-resolve)
    (should (plist-get (cadr (office-reader-deck--exec "comment.list")) :resolved))
    (should (equal "#9aa0a6" (plist-get (cl-find 1 office-reader-deck--decorations
                                                  :key (lambda (d) (plist-get d :comment)))
                                         :color)))
    (office-reader-deck-comment-delete)
    (should (equal '("first") (mapcar (lambda (c) (plist-get c :text))
                                      (office-reader-deck--exec "comment.list"))))))

(ert-deftest ordp-comments-pane-lists-every-slide-and-acts-on-the-line ()
  (ordp-test--editing
    (office-reader-deck-comment-add "on slide one")
    (office-reader-deck-goto 3)
    (office-reader-deck-comment-add "on slide four")
    (let ((deck (current-buffer)))
      (ordp-test--open (office-reader-deck-comments-pane))
      (with-current-buffer (ordp-test--pane 'comments)
        (should (eq major-mode 'office-reader-deck-comments-mode))
        (should (= 2 (length tabulated-list-entries)))
        (goto-char (point-min))
        (should (string-match-p "on slide one" (buffer-string)))
        (office-reader-deck-comments-visit)
        (should (= 0 (with-current-buffer deck (office-reader-deck-current-slide))))
        (let ((inhibit-message t))
          (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "ok")))
            (office-reader-deck-comments-reply)))
        (should (string-match-p "> Presenter: ok" (buffer-string)))
        (office-reader-deck-comments-resolve)
        (should (string-match-p "resolved" (buffer-string)))
        (office-reader-deck-comments-delete)
        (should (= 1 (length tabulated-list-entries)))))))

(ert-deftest ordp-comment-next-visits-the-next-comment-of-the-deck ()
  (ordp-test--editing
    (office-reader-deck-goto 2)
    (office-reader-deck-comment-add "late")
    (office-reader-deck-goto 0)
    (office-reader-deck-comment-next)
    (should (= 2 (office-reader-deck-current-slide)))
    (should (eql 0 office-reader-deck--comment-index))))

(ert-deftest ordp-annotations-on-slides-become-decorations ()
  (ordp-test--editing
    (setq office-reader-annotation--sidecars
          (list (office-reader-annotation-sidecar-create
                 :file "x.annotations.org" :encoding 'org :document "sample.pptx"
                 :records (list (list :id "n1" :kind "note" :color "yellow" :note "Rework"
                                      :quote "" :location "slide=1;rect=72,36,144,18")
                                (list :id "n2" :kind "note" :color "yellow" :note "Elsewhere"
                                      :quote "" :location "slide=2;rect=0,0,10,10")))))
    (office-reader-deck--redisplay)
    (should (equal '("Rework") (mapcar (lambda (d) (plist-get d :note)) office-reader-deck--decorations)))
    (office-reader-deck-goto 1)
    (should (equal '("Elsewhere") (mapcar (lambda (d) (plist-get d :note))
                                          office-reader-deck--decorations)))))

;;;; External annotations

(ert-deftest ordp-annotating-selected-shapes-writes-a-slide-rect-record-and-draws-it ()
  (ordp-test--editing
    (let* ((office-reader-annotation-format 'el)
           (office-reader-annotation-directory (make-temp-file "ordp-ann" t))
           (id (plist-get (car (office-reader-deck--slide-shapes)) :id)))
      (setq office-reader-annotation--sidecars nil)
      (office-reader-execute "selection.select" (list :ids (vector id)))
      (let* ((anchor (office-reader-annotation-selection 'deck office-reader--doc))
             (loc (plist-get anchor :location)))
        (should (= 1 (plist-get loc :slide)))
        (should (equal "Northern Lights" (plist-get anchor :quote)))
        (let ((rect (car (plist-get loc :rects))))
          (should (< (abs (- 120.0 (nth 0 rect))) 0.01))
          (should (< (abs (- 188.0 (nth 3 rect))) 0.01))))
      (let ((inhibit-message t))
        (office-reader-annotate-note "Fix the title"))
      (let ((record (car (office-reader-annotation-records))))
        (should (string-match-p "\\`slide=1;rect=120,88,720,188\\'" (plist-get record :location)))
        (should (equal "Fix the title" (plist-get record :note))))
      (should (equal '("Fix the title") (mapcar (lambda (d) (plist-get d :note))
                                                office-reader-deck--decorations))))))

;;;; Animations, selection and properties

(ert-deftest ordp-animation-pane-lists-reorders-and-times ()
  (ordp-test--editing
    (office-reader-deck-goto 3)
    (let ((count (length (office-reader-deck--exec "animation.get")))
          (first-shape (plist-get (car (office-reader-deck--exec "animation.get")) :shape)))
      (should (= count 4))
      (ordp-test--open (office-reader-deck-animations-pane))
      (with-current-buffer (ordp-test--pane 'animations)
        (should (= count (length tabulated-list-entries)))
        (goto-char (point-min))
        (office-reader-deck-animations-later)
        (should (eql first-shape (plist-get (nth 1 (office-reader-deck-pane--in-deck
                                                    (office-reader-deck--exec "animation.get")))
                                            :shape)))
        (goto-char (point-min))
        (office-reader-deck-animations-cycle-start)
        (should (equal "onClick"
                       (plist-get (car (office-reader-deck-pane--in-deck
                                        (office-reader-deck--exec "animation.get")))
                                  :start)))
        (goto-char (point-min))
        (office-reader-deck-animations-set-duration 1250)
        (should (= 1250 (plist-get (car (office-reader-deck-pane--in-deck
                                         (office-reader-deck--exec "animation.get")))
                                   :durationMs)))
        (goto-char (point-min))
        (office-reader-deck-animations-remove)
        (should (= (1- count) (length tabulated-list-entries)))))))

(ert-deftest ordp-selection-pane-selects-hides-and-renames ()
  (ordp-test--editing
    (ordp-test--open (office-reader-deck-selection-pane))
    (with-current-buffer (ordp-test--pane 'selection)
      (should (= 3 (length tabulated-list-entries)))
      (goto-char (point-min))
      (let ((id (plist-get (tabulated-list-get-id) :id)))
        (office-reader-deck-selection-select)
        (should (equal (list id) (office-reader-deck-pane--in-deck (office-reader-deck--selected-ids))))
        (office-reader-deck-selection-toggle-visible)
        (should (plist-get (plist-get (office-reader-deck-pane--in-deck
                                       (office-reader-deck--exec "shape.inspect" (list :id id)))
                                      :shape)
                           :hidden))
        (should (string-match-p "hidden" (buffer-string)))
        (office-reader-deck-selection-rename "Renamed")
        (should (string-match-p "Renamed" (buffer-string)))
        (office-reader-deck-selection-show-all)
        (should-not (string-match-p "hidden" (buffer-string)))))))

(ert-deftest ordp-properties-pane-applies-shape-and-slide-fields ()
  (ordp-test--editing
    (let ((deck (current-buffer))
          (id (plist-get (car (office-reader-deck--slide-shapes)) :id)))
      (ordp-test--open (office-reader-deck-properties-pane))
      (with-current-buffer (ordp-test--pane 'properties)
        (should (string-match-p "Slide 1" (buffer-string)))
        (should (assq :layout (mapcar (lambda (f) (cons (car f) f)) office-reader-deck-properties--fields))))
      (with-current-buffer deck
        (office-reader-execute "selection.select" (list :ids (vector id))))
      (with-current-buffer (ordp-test--pane 'properties)
        (should (string-match-p "Title 1" (buffer-string)))
        (let ((field (lambda (name) (nth 1 (assq name office-reader-deck-properties--fields)))))
          (widget-value-set (funcall field :x) "200")
          (widget-value-set (funcall field :fill) "#ff0000")
          (office-reader-deck-properties-apply))
        (let ((detail (plist-get (office-reader-deck-pane--in-deck
                                  (office-reader-deck--exec "shape.inspect" (list :id id)))
                                 :shape)))
          (should (= 200.0 (plist-get (plist-get detail :xfrm) :x))))
        (should (equal "#FF0000" (upcase (plist-get (cl-find id (office-reader-deck-pane--in-deck
                                                                   (office-reader-deck--slide-shapes))
                                                              :key (lambda (s) (plist-get s :id)))
                                                     :fill)))))
      (with-current-buffer deck
        (office-reader-execute "edit.deselect"))
      (with-current-buffer (ordp-test--pane 'properties)
        (let ((field (lambda (name) (nth 1 (assq name office-reader-deck-properties--fields)))))
          (widget-value-set (funcall field :layout) "Blank")
          (office-reader-deck-properties-apply))
        (should (equal "Blank" (plist-get (office-reader-deck-pane--in-deck
                                           (office-reader-deck--exec "slide.inspect"))
                                          :layout)))))))

(ert-deftest ordp-properties-reject-bad-numbers ()
  (ordp-test--editing
    (let ((id (plist-get (car (office-reader-deck--slide-shapes)) :id)))
      (office-reader-execute "selection.select" (list :ids (vector id)))
      (ordp-test--open (office-reader-deck-properties-pane))
      (with-current-buffer (ordp-test--pane 'properties)
        (widget-value-set (nth 1 (assq :w office-reader-deck-properties--fields)) "wide")
        (should-error (office-reader-deck-properties-apply) :type 'user-error)))))

;;;; Views

(ert-deftest ordp-hidden-slides-are-marked-in-the-thumbnails ()
  (ordp-test--editing
    (office-reader-execute "slide.hide" (list :index 1 :hidden t))
    (should (equal '(1) (office-reader-deck--hidden-slides)))
    (office-reader-deck-toggle-layout)
    (with-current-buffer office-reader-deck--thumbnails-buffer
      (should (string-match-p "⊘ What we'll cover" (buffer-string)))
      (should-not (string-match-p "⊘ Northern" (buffer-string))))))

(ert-deftest ordp-sections-fold-in-the-thumbnail-pane ()
  (ordp-test--editing
    (office-reader-deck-toggle-layout)
    (with-current-buffer office-reader-deck--thumbnails-buffer
      (goto-char (point-min))
      (should (string-match-p "▾ Introduction" (buffer-string)))
      (office-reader-deck-thumbnails-toggle-section)
      (should (string-match-p "▸ Introduction" (buffer-string)))
      (should (cl-some (lambda (o) (overlay-get o 'invisible)) (overlays-in (point-min) (point-max))))
      (let ((hidden (cl-loop for o in (overlays-in (point-min) (point-max))
                             when (overlay-get o 'invisible)
                             return (buffer-substring (overlay-start o) (overlay-end o)))))
        (should (string-match-p "Northern Lights" hidden))
        (should-not (string-match-p "The Science" hidden)))
      (goto-char (point-min))
      (office-reader-deck-thumbnails-toggle-section)
      (should-not (cl-some (lambda (o) (overlay-get o 'invisible)) (overlays-in (point-min) (point-max))))
      (should (string-match-p "▾ Introduction" (buffer-string))))))

(ert-deftest ordp-sorter-draws-every-slide-moves-and-hides ()
  (ordp-test--editing
    (office-reader-deck-sorter-view)
    (should (eq major-mode 'office-reader-deck-sorter-mode))
    (should (equal (number-sequence 0 7) (sort (copy-sequence office-reader-deck-sorter--order) #'<)))
    (should (string-match-p "▾ Science" (buffer-string)))
    (office-reader-deck-sorter-right)
    (should (= 1 office-reader-deck-sorter--cursor))
    (office-reader-deck-sorter-move-later)
    (should (equal "The Science" (office-reader-deck-pane--in-deck
                                  (office-reader-deck--title office-reader--doc 1))))
    (should (= 2 office-reader-deck-sorter--cursor))
    (office-reader-deck-sorter-toggle-hidden)
    (should (equal '(2) (office-reader-deck-pane--in-deck (office-reader-deck--hidden-slides))))
    (should (string-match-p "⊘" (buffer-string)))
    (office-reader-deck-sorter-open)
    (should (eq major-mode 'office-reader-deck-mode))
    (should (= 2 (office-reader-deck-current-slide)))))

(ert-deftest ordp-outline-edits-apply-to-the-slides ()
  (ordp-test--editing
    (ordp-test--open (office-reader-deck-outline-view))
    (with-current-buffer (ordp-test--pane 'outline)
      (should (eq major-mode 'office-reader-deck-outline-mode))
      (goto-char (point-min))
      (should (looking-at "\\* Northern Lights"))
      (should (string-match-p "^\\*\\* The science: solar wind" (buffer-string)))
      (let ((inhibit-read-only t))
        (goto-char (point-min))
        (search-forward "Northern Lights")
        (replace-match "Southern Lights" t t)
        (goto-char (point-max))
        (insert "* A brand new slide\n** first point\n** second point\n"))
      (set-buffer-modified-p t)
      (office-reader-deck-outline-apply)
      (should-not (buffer-modified-p)))
    (should (= 9 office-reader--page-count))
    (should (equal "Southern Lights" (office-reader-deck--title office-reader--doc 0)))
    (should (string-match-p "A brand new slide" (office-reader-deck-dyn-slide-text office-reader--doc 8)))
    (should (string-match-p "second point" (office-reader-deck-dyn-slide-text office-reader--doc 8)))))

(ert-deftest ordp-outline-removing-a-heading-deletes-the-slide ()
  (ordp-test--editing
    (ordp-test--open (office-reader-deck-outline-view))
    (with-current-buffer (ordp-test--pane 'outline)
      (goto-char (point-min))
      (forward-line 1)
      (let ((inhibit-read-only t))
        (goto-char (point-min))
        (re-search-forward "^\\* What we'll cover")
        (beginning-of-line)
        (let ((start (point)))
          (re-search-forward "^\\* The Science")
          (delete-region start (match-beginning 0))))
      (set-buffer-modified-p t)
      (office-reader-deck-outline-apply))
    (should (= 7 office-reader--page-count))
    (should (equal "The Science" (office-reader-deck--title office-reader--doc 1)))))

(ert-deftest ordp-master-view-draws-the-layout-and-closes ()
  (ordp-test--editing
    (let ((slide (office-reader-deck--render 0 400)))
      (ordp-test--open (office-reader-deck-masters-pane))
      (with-current-buffer (ordp-test--pane 'masters)
        (should (string-match-p "Title and Content" (buffer-string)))
        (goto-char (point-min))
        (forward-line 2)
        (office-reader-deck-masters-visit))
      (should (office-reader-deck--master-view-p))
      (should (equal "layout" (plist-get (office-reader-deck--view-target) :kind)))
      (should-not (equal slide (office-reader-deck--render 0 400)))
      (should (string-match-p "Layout 2" (substring-no-properties (office-reader-deck--mode-line))))
      (with-current-buffer (ordp-test--pane 'masters)
        (office-reader-deck-masters-close))
      (should-not (office-reader-deck--master-view-p))
      (should (equal slide (office-reader-deck--render 0 400))))))

(ert-deftest ordp-master-pane-inserts-renames-and-deletes-layouts ()
  (ordp-test--editing
    (let ((layouts (lambda () (append (plist-get (car (append (office-reader-deck-dyn-masters
                                                               office-reader--doc)
                                                              nil))
                                                 :layouts)
                                      nil))))
      (ordp-test--open (office-reader-deck-masters-pane))
      (with-current-buffer (ordp-test--pane 'masters)
        (goto-char (point-min))
        (forward-line 1)
        (office-reader-deck-masters-insert-layout "Mine")
        (should (member "Mine" (office-reader-deck-pane--in-deck (funcall layouts)))))
      (let ((index (cl-position "Mine" (funcall layouts) :test #'equal)))
        (with-current-buffer (ordp-test--pane 'masters)
          (goto-char (point-min))
          (forward-line (1+ index))
          (office-reader-deck-masters-rename "Renamed layout")
          (should (member "Renamed layout" (office-reader-deck-pane--in-deck (funcall layouts))))
          (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
            (office-reader-deck-masters-delete))
          (should-not (member "Renamed layout" (office-reader-deck-pane--in-deck (funcall layouts)))))))))

;;;; Workspaces

(ert-deftest ordp-properties-pane-opens-beside-the-thumbnails-slide-and-notes ()
  (ordp-test--editing
    (office-reader-deck-toggle-layout)
    (should (= 3 (length (window-list))))
    (ordp-test--open (office-reader-deck-properties-pane))
    (should (= 4 (length (window-list))))
    (let ((pane (get-buffer-window (ordp-test--pane 'properties))))
      (should (eq 'right (window-parameter pane 'window-side)))
      (should (> (window-pixel-left pane)
                 (window-pixel-left (get-buffer-window ordp-test--deck)))))
    (with-current-buffer ordp-test--deck
      (office-reader-execute "selection.select"
                             (list :ids (vector (plist-get (car (office-reader-deck--slide-shapes)) :id)))))
    (with-current-buffer (ordp-test--pane 'properties)
      (should (string-match-p "Title 1" (buffer-string))))
    ;; Starting a show from the pane window must not trip over the side window.
    (let ((office-reader-deck-show-new-frame nil))
      (with-current-buffer ordp-test--deck (office-reader-deck-show-from-current))
      (with-current-buffer "*Slide Show: sample.pptx*" (office-reader-deck-show-end)))))

(ert-deftest ordp-notes-page-view-splits-slide-and-notes-evenly ()
  (ordp-test--editing
    (office-reader-deck-notes-page-view)
    (should (= 2 (length (window-list))))
    (let* ((notes-buffer (buffer-local-value 'office-reader-deck--notes-buffer ordp-test--deck))
           (main (get-buffer-window ordp-test--deck))
           (notes (get-buffer-window notes-buffer)))
      (should (< (abs (- (window-total-height main) (window-total-height notes))) 2))
      (should (eq notes (selected-window)))
      (should (equal (office-reader-deck-dyn-notes
                      (buffer-local-value 'office-reader--doc ordp-test--deck) 0)
                     (with-current-buffer notes-buffer (buffer-string)))))))

;;;; Guides

(ert-deftest ordp-guide-drag-moves-the-guide-under-the-pointer ()
  (ordp-test--editing
    (office-reader-execute "guide.add" (list :vertical t :pos 480))
    (let* ((guides (office-reader-deck--exec "guide.list"))
           (at (* 480 office-reader-deck--px-per-pt)))
      (should (eql 0 (office-reader-deck-overlay-guide-at guides (cons (+ at 2) 100))))
      (should-not (office-reader-deck-overlay-guide-at guides (cons (+ at 30) 100)))
      (office-reader-deck-overlay-drag-guide 0 (car guides) (cons (* 300 office-reader-deck--px-per-pt) 10))
      (should (= 300.0 (plist-get (car (office-reader-deck--exec "guide.list")) :pos))))))

(ert-deftest ordp-guides-gridlines-and-rulers-reach-the-slide-svg ()
  (ordp-test--editing
    (office-reader-execute "guide.add" (list :vertical t :pos 100))
    (let ((svg (funcall (office-reader-deck-overlay--layers (office-reader-deck-dyn-slide-size
                                                             office-reader--doc))
                        1.0)))
      (should (string-match-p (regexp-quote office-reader-deck-guide-color) svg))
      (should-not (string-match-p "stroke-dasharray=\"1 3\"" svg)))
    (setq office-reader-deck--show-gridlines t office-reader-deck--show-rulers t)
    (let ((svg (funcall (office-reader-deck-overlay--layers (office-reader-deck-dyn-slide-size
                                                             office-reader--doc))
                        1.0)))
      (should (string-match-p "stroke-dasharray=\"1 3\"" svg))
      (should (string-match-p "<text" svg)))
    (setq office-reader-deck--show-guides nil office-reader-deck--show-gridlines nil
          office-reader-deck--show-rulers nil)
    (should-not (office-reader-deck-overlay--layers (office-reader-deck-dyn-slide-size
                                                     office-reader--doc)))))

;;;; Slide show tools and presenter

(defmacro ordp-test--show (&rest body)
  "Start a slide show of the sample deck without a new frame and run BODY in its buffer."
  (declare (indent 0))
  `(ordp-test--editing
     (let ((office-reader-deck-show-new-frame nil))
       (office-reader-deck-show-from-start)
       (unwind-protect
           (with-current-buffer "*Slide Show: sample.pptx*" ,@body)
         (when-let* ((b (get-buffer "*Slide Show: sample.pptx*")))
           (with-current-buffer b (office-reader-deck-show-end)))))))

(ert-deftest ordp-show-keys-reach-the-new-tools ()
  (let ((map (office-reader-deck-show-keymap)))
    (should (eq (keymap-lookup map "H") #'office-reader-deck-show-highlighter))
    (should (eq (keymap-lookup map "C-l") #'office-reader-deck-show-laser))
    (should (eq (keymap-lookup map "C-e") #'office-reader-deck-show-eraser))
    (should (eq (keymap-lookup map "E") #'office-reader-deck-show-erase-all))
    (should (eq (keymap-lookup map "+") #'office-reader-deck-show-zoom-in))
    (should (eq (keymap-lookup map "z") #'office-reader-deck-show-zoom-reset))
    (should (eq (keymap-lookup map "v") #'office-reader-deck-presenter-view))))

(ert-deftest ordp-show-highlighter-and-pen-strokes-erase ()
  (ordp-test--show
    (office-reader-deck-show-highlighter)
    (should (eq 'highlighter office-reader-deck--show-tool))
    (office-reader-deck--show-add-stroke (cons 'highlighter '((10 . 10) (200 . 10))) nil)
    (office-reader-deck-show-pen)
    (office-reader-deck--show-add-stroke '((10 . 400) (200 . 400)) nil)
    (should (= 2 (length (gethash 0 office-reader-deck--show-ink))))
    (office-reader-deck-show-eraser)
    (office-reader-deck--show-erase-near '((100 . 12)))
    (should (equal '(((10 . 400) (200 . 400))) (gethash 0 office-reader-deck--show-ink)))
    (office-reader-deck-show-erase-all)
    (should-not (gethash 0 office-reader-deck--show-ink))))

(ert-deftest ordp-show-zoom-magnifies-and-resets ()
  (ordp-test--show
    (should-not office-reader-deck--show-zoom)
    (office-reader-deck-show-zoom-in)
    (should (= 1.5 (car office-reader-deck--show-zoom)))
    (office-reader-deck-show-zoom-in)
    (should (= 2.25 (car office-reader-deck--show-zoom)))
    (office-reader-deck-show-next)
    (should-not office-reader-deck--show-zoom)
    (office-reader-deck-show-zoom-in)
    (office-reader-deck-show-zoom-reset)
    (should-not office-reader-deck--show-zoom)))

(ert-deftest ordp-presenter-view-follows-the-show-and-forwards-keys ()
  (ordp-test--show
    (let ((show (current-buffer)))
      (office-reader-deck-presenter-view)
      (should (buffer-live-p office-reader-deck--presenter))
      (with-current-buffer office-reader-deck--presenter
        (should (eq major-mode 'office-reader-deck-presenter-mode))
        (should (string-match-p "Welcome everyone" (buffer-string)))
        (should (string-match-p "Next" (buffer-string)))
        (should (string-match-p "Slide 1 / 8" (office-reader-deck--presenter-header)))
        (should (string-match-p "Elapsed 0:00:0" (office-reader-deck--presenter-header)))
        (let ((last-command-event ?\s))
          (cl-letf (((symbol-function 'this-command-keys-vector) (lambda () (vector ?\s))))
            (office-reader-deck-presenter-forward))))
      (with-current-buffer show
        (should (= 1 office-reader-deck--show-index)))
      (with-current-buffer office-reader-deck--presenter
        (should (string-match-p "Slide 2 / 8" (office-reader-deck--presenter-header)))
        (should-not (string-match-p "Welcome everyone" (buffer-string)))))))

(ert-deftest ordp-ending-the-show-closes-the-presenter-view ()
  (ordp-test--editing
    (let ((office-reader-deck-show-new-frame nil))
      (office-reader-deck-show-from-start)
      (with-current-buffer "*Slide Show: sample.pptx*"
        (office-reader-deck-presenter-view)
        (should (get-buffer "*Presenter: sample.pptx*"))
        (office-reader-deck-show-end))
      (should-not (get-buffer "*Presenter: sample.pptx*")))))

(provide 'office-reader-deck-panes-test)
;;; office-reader-deck-panes-test.el ends here
