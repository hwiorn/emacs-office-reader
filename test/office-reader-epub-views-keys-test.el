;;; office-reader-epub-views-keys-test.el --- Foliate's shortcuts in the EPUB reader  -*- lexical-binding: t; -*-

;; Every Foliate shortcut that has a meaning in Emacs is pressed in a book
;; buffer and must run the command (and have the effect) the command map
;; promises.  Uses long.epub; helpers come from office-reader-epub-test.el and
;; office-reader-epub-views-location-test.el.

(require 'ert)
(require 'cl-lib)
(require 'office-reader-epub)
(require 'office-reader-epub-test)
(require 'office-reader-epub-views-location-test)

(defconst orepv--foliate-keys
  '(("n" . office-reader-epub-next-page) ("p" . office-reader-epub-previous-page)
    ("SPC" . office-reader-epub-scroll-forward) ("S-SPC" . office-reader-epub-previous-page)
    ("<next>" . office-reader-epub-next-page) ("<prior>" . office-reader-epub-previous-page)
    ("h" . office-reader-epub-go-left) ("l" . office-reader-epub-go-right)
    ("j" . office-reader-epub-scroll-line-down) ("k" . office-reader-epub-scroll-line-up)
    ("M-<left>" . office-reader-epub-history-back) ("M-<right>" . office-reader-epub-history-forward)
    ("<f9>" . office-reader-epub-sidebar) ("C-t" . office-reader-epub-toc-sidebar)
    ("C-M-a" . office-reader-epub-annotations-sidebar) ("C-M-d" . office-reader-epub-bookmarks-sidebar)
    ("/" . office-reader-epub-search-book) ("C-f" . office-reader-epub-search-book)
    ("M-s n" . office-reader-epub-search-next) ("M-s p" . office-reader-epub-search-previous)
    ("<f3>" . office-reader-epub-search-next) ("S-<f3>" . office-reader-epub-search-previous)
    ("<f5>" . office-reader-epub-reload) ("+" . office-reader-epub-font-size-increase)
    ("-" . office-reader-epub-font-size-decrease) ("0" . office-reader-epub-font-size-reset)
    ("<f11>" . office-reader-epub-fullscreen) ("C-l" . office-reader-epub-show-location)
    ("C-d" . office-reader-epub-bookmark-toggle) ("M-," . office-reader-epub-view-settings)
    ("M-RET" . office-reader-epub-properties-pane) ("c" . office-reader-epub-toggle-paginated)
    ("M-g l" . office-reader-epub-goto-location) ("M-g %" . office-reader-epub-goto-percent)
    ("C-c C-w h" . office-reader-annotate-highlight) ("C-c C-w u" . office-reader-epub-annotate-underline)
    ("C-c C-w s" . office-reader-epub-annotate-squiggly)
    ("C-c C-w x" . office-reader-epub-annotate-strikethrough)
    ("C-c C-w n" . office-reader-annotate-note) ("C-c C-w w" . office-reader-epub-copy)
    ("C-c C-w c" . office-reader-epub-copy-citation) ("C-c C-w e" . office-reader-epub-export-annotations)
    ("C-c C-w l" . office-reader-annotations-list) ("C-c C-d" . office-reader-epub-lookup-word)
    ("C-c C-a s" . office-reader-epub-read-aloud-start) ("C-c C-o" . office-reader-epub-view-image))
  "Foliate's shortcuts (and this reader's own for the actions Foliate has in menus), and their commands.")

(ert-deftest orepv-every-foliate-shortcut-runs-its-command-in-the-book ()
  (orep-test--require-module)
  (orepv--with-long-book
    (pcase-dolist (`(,key . ,command) orepv--foliate-keys)
      (should (equal (list key command) (list key (key-binding (kbd key))))))))

(ert-deftest orepv-keys-turn-pages-and-walk-the-location-history ()
  (orep-test--require-module)
  (orepv--with-long-book
    (let ((start (window-start)))
      (call-interactively (key-binding (kbd "l")))
      (should (> (window-start) start))
      (call-interactively (key-binding (kbd "h")))
      (should (= start (window-start)))
      (call-interactively (key-binding (kbd "n")))
      (call-interactively (key-binding (kbd "S-SPC")))
      (should (= start (window-start))))
    (office-reader-epub-goto 2)
    (call-interactively (key-binding (kbd "M-<left>")))
    (should (= 0 (office-reader-epub--chapter-at)))
    (call-interactively (key-binding (kbd "M-<right>")))
    (should (= 2 (office-reader-epub--chapter-at)))))

(ert-deftest orepv-keys-open-and-close-the-sidebar-panels ()
  (orep-test--require-module)
  (orepv--with-long-book
    (delete-other-windows)
    (dolist (key '("C-t" "C-M-a" "C-M-d"))
      (call-interactively (key-binding (kbd key)))
      (should (= 2 (length (window-list))))
      (call-interactively (key-binding (kbd key)))
      (should (= 1 (length (window-list)))))
    (call-interactively (key-binding (kbd "<f9>")))
    (should (= 2 (length (window-list))))
    (call-interactively (key-binding (kbd "<f9>")))
    (should (= 1 (length (window-list))))))

(ert-deftest orepv-search-keys-find-then-step-through-the-matches ()
  (orep-test--require-module)
  (orepv--with-long-book
    (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "Paragraph 1 of chapter")))
      (call-interactively (key-binding (kbd "/"))))
    (should (looking-at "Paragraph 1 of chapter 1"))
    (call-interactively (key-binding (kbd "<f3>")))
    (should (looking-at "Paragraph 1 of chapter 2"))
    (call-interactively (key-binding (kbd "M-s n")))
    (should (looking-at "Paragraph 1 of chapter 3"))
    (call-interactively (key-binding (kbd "S-<f3>")))
    (should (looking-at "Paragraph 1 of chapter 2"))
    (call-interactively (key-binding (kbd "M-s p")))
    (should (looking-at "Paragraph 1 of chapter 1"))))

(ert-deftest orepv-the-reading-keys-do-not-reach-the-edit-keymap ()
  (orep-test--require-module)
  (orepv--with-long-book
    (dolist (key '("C-t" "C-d" "C-f" "C-l" "h" "l" "/"))
      (let ((edit (plist-get (office-reader-commands-table 'epub) :edit)))
        (should-not (and (keymapp edit) (keymap-lookup edit key)))))))

(provide 'office-reader-epub-views-keys-test)
;;; office-reader-epub-views-keys-test.el ends here
