;;; office-reader-deck-overlay-test.el --- What the deck draws over a slide  -*- lexical-binding: t; -*-

;; The comment markers, annotation highlights, guides, gridlines and rulers
;; drawn over a slide, and the comment hit target.  These tests need no
;; module: they feed the drawing functions engine-shaped data.

(require 'ert)
(require 'cl-lib)
(require 'office-reader-deck)
(require 'office-reader-annotate)

(defconst ordo-test--comment
  '(:author "Ada" :text "Check the axis" :x 72.0 :y 36.0 :resolved nil :replies ((:author "Bo" :text "ok"))))

(ert-deftest ordo-comment-marker-sits-at-the-comments-point-position ()
  (let* ((d (office-reader-deck-overlay-comment-decoration ordo-test--comment 3))
         (b (plist-get d :bounds)))
    (should (= (plist-get b :x) (* 72.0 office-reader-deck--px-per-pt)))
    (should (= (plist-get b :y) (* 36.0 office-reader-deck--px-per-pt)))
    (should (eq (plist-get d :comment) 3))
    (should (string-match-p "Ada: Check the axis \\[\\+1\\]" (plist-get d :note)))
    (should (equal (plist-get d :color) office-reader-deck-comment-color))))

(ert-deftest ordo-resolved-comment-marker-is-grey-and-says-so ()
  (let ((d (office-reader-deck-overlay-comment-decoration
            (plist-put (copy-sequence ordo-test--comment) :resolved t) 0)))
    (should (equal (plist-get d :color) "#9aa0a6"))
    (should (string-match-p "(resolved)" (plist-get d :note)))))

(ert-deftest ordo-comment-hit-test-finds-the-marker-under-the-point ()
  (let* ((decorations (list (office-reader-deck-overlay-comment-decoration ordo-test--comment 0)
                            (list :bounds '(:x 0.0 :y 0.0 :width 500.0 :height 500.0)) ; not a comment
                            (office-reader-deck-overlay-comment-decoration
                             (list :x 200.0 :y 100.0) 1)))
         (x0 (* 72.0 office-reader-deck--px-per-pt))
         (y0 (* 36.0 office-reader-deck--px-per-pt)))
    (should (eql (office-reader-deck-overlay-comment-at decorations (cons (+ x0 5) (+ y0 5))) 0))
    (should (eql (office-reader-deck-overlay-comment-at
                  decorations (cons (* 200.0 office-reader-deck--px-per-pt)
                                    (* 100.0 office-reader-deck--px-per-pt)))
                 1))
    (should-not (office-reader-deck-overlay-comment-at decorations (cons (+ x0 5) (+ y0 400))))
    (should-not (office-reader-deck-overlay-comment-at decorations (cons (+ x0 400) (+ y0 5))))
    (should-not (office-reader-deck-overlay-comment-at decorations (cons (+ x0 400) (+ y0 400))))))

(ert-deftest ordo-annotation-decorations-follow-the-slide-and-scale-points ()
  (with-temp-buffer
    (let* ((on-2 (list :id "a" :kind "highlight" :color "yellow" :note "Mind this"
                       :location "slide=2;rect=72,36,144,18"))
           (on-3 (list :id "b" :kind "note" :color "yellow" :note ""
                       :location "slide=3"))
           (decorations (office-reader-deck-overlay-annotation-decorations
                         1 (list on-2 on-3))))
      (should (= (length decorations) 1))
      (let ((b (plist-get (car decorations) :bounds)))
        (should (= (plist-get b :x) (* 72 office-reader-deck--px-per-pt)))
        (should (= (plist-get b :width) (* 144 office-reader-deck--px-per-pt))))
      (should (equal (plist-get (car decorations) :note) "Mind this"))
      (let ((marker (car (office-reader-deck-overlay-annotation-decorations 2 (list on-3)))))
        (should (plist-get marker :marker))))))

(ert-deftest ordo-guides-draw-vertical-and-horizontal-lines-in-the-guide-colour ()
  (let ((svg (office-reader-deck-overlay-guides-svg
              '((:vertical t :pos 100.0) (:vertical nil :pos 50.0)) 720.0 405.0 2.0)))
    (should (string-match-p "x1=\"200.0\" y1=\"0.0\" x2=\"200.0\" y2=\"810.0\"" svg))
    (should (string-match-p "x1=\"0.0\" y1=\"100.0\" x2=\"1440.0\" y2=\"100.0\"" svg))
    (should (string-match-p (regexp-quote office-reader-deck-guide-color) svg))))

(defun ordo-test--count (regexp string)
  "Number of matches of REGEXP in STRING."
  (with-temp-buffer
    (insert string)
    (goto-char (point-min))
    (how-many regexp)))

(ert-deftest ordo-gridlines-are-one-per-spacing ()
  (let* ((svg (office-reader-deck-overlay-grid-svg 100.0 50.0 1.0 25.0))
         (lines (ordo-test--count "<line" svg)))
    ;; verticals at 25, 50, 75 and horizontals at 25.
    (should (= lines 4))))

(ert-deftest ordo-rulers-number-every-inch ()
  (let ((svg (office-reader-deck-overlay-rulers-svg 288.0 144.0 1.0)))
    ;; 288 pt = 4 inch wide, 144 pt = 2 inch high: labels 1 2 3 4 and 1 2.
    (should (= 6 (ordo-test--count "<text" svg)))
    (should (string-match-p ">4</text>" svg))))

(ert-deftest ordo-overlay-svg-puts-layers-and-decorations-between-slide-and-selection ()
  (let ((svg (office-reader-deck-overlay-svg
              "PNG" 200 100 1.0 '((10 10 20 20)) nil nil
              (lambda (f) (format "<g class=\"layers\" data-f=\"%.1f\"/>" f))
              (list (office-reader-deck-overlay-comment-decoration ordo-test--comment 0)))))
    (should (string-match-p "<g class=\"layers\" data-f=\"1.0\"/>" svg))
    (should (< (string-match "<image" svg) (string-match "layers" svg)
               (string-match "class=\"selection\"" svg)))
    (should (string-match-p (regexp-quote office-reader-deck-comment-color) svg))))

(ert-deftest ordo-highlighter-and-laser-strokes-draw-differently-from-the-pen ()
  (let ((svg (office-reader-deck-overlay-svg
              "PNG" 200 100 1.0 nil nil
              (list '((0 . 0) (5 . 5))
                    '(highlighter (0 . 10) (50 . 10))
                    '(laser (3 . 4) (30 . 40))))))
    (should (string-match-p "class=\"ink\"" svg))
    (should (string-match-p "class=\"highlight\"[^>]*stroke-opacity=\"0.4\"" svg))
    (should (string-match-p "<circle class=\"laser\" cx=\"30.0\" cy=\"40.0\"" svg))))

(provide 'office-reader-deck-overlay-test)
;;; office-reader-deck-overlay-test.el ends here
