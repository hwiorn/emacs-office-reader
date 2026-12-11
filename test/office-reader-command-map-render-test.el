;;; office-reader-command-map-render-test.el --- Tests for the review renderer  -*- lexical-binding: t; -*-

(require 'ert)
(require 'office-reader-command-map-render)

(defconst ocmr-test--engine
  '((source . "fixture") (rev . "abc")
    (commands . [((id . "format.bold") (label . "Bold") (menu . ["Home" "Font"]))
                 ((id . "debug.dump") (label . "Dump") (menu . []))])))

(defconst ocmr-test--rows
  '((:id "format.bold" :ko "굵게" :keys (:mac "s-b" :cua "C-b") :evil (:visual "g b")
     :context (text selection) :strip t)
    (:id "debug.dump" :hidden "engine diagnostics")
    (:id "ui.zoom-in" :ko "확대" :en "Zoom In" :menu ("View") :mode both :keys (:office "C-+"))))

(defun ocmr-test--render ()
  (office-reader-command-map-render-org 'word ocmr-test--rows ocmr-test--engine))

(ert-deftest ocmr-header-names-format-source-and-rev ()
  (let ((out (ocmr-test--render)))
    (should (string-match-p "^#\\+TITLE: .*word" out))
    (should (string-match-p "fixture" out))
    (should (string-match-p "abc" out))))

(ert-deftest ocmr-row-shows-labels-keys-context ()
  (let ((out (ocmr-test--render)))
    (should (string-match-p
             "| 굵게 | Bold | =s-b= | =C-b= | | | | | visual: =g b= | text, selection | ✓ |"
             out))))

(ert-deftest ocmr-engine-label-and-menu-fill-missing-row-values ()
  (should (string-match-p "^\\*\\* Home › Font$" (ocmr-test--render))))

(ert-deftest ocmr-ui-rows-use-their-own-menu-and-english ()
  (let ((out (ocmr-test--render)))
    (should (string-match-p "^\\*\\* View$" out))
    (should (string-match-p "| 확대 | Zoom In |" out))))

(ert-deftest ocmr-hidden-rows-are-listed-with-reason ()
  (should (string-match-p "| =debug.dump= | Dump | engine diagnostics |"
                          (ocmr-test--render))))

(ert-deftest ocmr-summary-counts-rows ()
  (let ((out (ocmr-test--render)))
    (should (string-match-p "visible 2" out))
    (should (string-match-p "hidden 1" out))
    (should (string-match-p "tool strip 1" out))))

(ert-deftest ocmr-key-with-pipe-renders-outside-verbatim ()
  (let ((out (office-reader-command-map-render-org
              'word '((:id "ui.split" :ko "나누기" :en "Split" :menu ("Edit") :mode both
                       :keys (:emacs "C-c |") :evil (:visual "g |")))
              ocmr-test--engine)))
    (should (string-match-p "| =C-c= \\\\vert{} |" out))
    (should (string-match-p "| visual: =g= \\\\vert{} |" out))
    (should-not (string-match-p "=[^=|]*\\\\vert{}[^=|]*=" out))))

(provide 'office-reader-command-map-render-test)
;;; office-reader-command-map-render-test.el ends here
