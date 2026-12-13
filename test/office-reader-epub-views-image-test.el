;;; office-reader-epub-views-image-test.el --- EPUB image viewer  -*- lexical-binding: t; -*-

;; The picture at point opens in a full window and can be zoomed and closed.
;; Uses long.epub (a picture in the first chapter); helpers come from
;; office-reader-epub-test.el and office-reader-epub-views-location-test.el.

(require 'ert)
(require 'cl-lib)
(require 'office-reader-epub)
(require 'office-reader-epub-test)
(require 'office-reader-epub-views-location-test)

(defun orepv--mark-picture ()
  "Mark the text at point as the picture of the book, as the renderer does in a GUI."
  (let ((start (point)))
    (add-text-properties start (1+ start) (list 'office-reader-epub-image "OEBPS/pic.png"))
    start))

(ert-deftest orepv-the-picture-opens-in-a-viewer-taking-the-window ()
  (orep-test--require-module)
  (orepv--with-long-book
    (delete-other-windows)
    (let ((book (current-buffer))
          (inhibit-read-only t))
      (orep-test--goto-text "See the note")
      (orepv--mark-picture)
      (should-error (office-reader-epub-view-image) :type 'user-error)
      (cl-letf (((symbol-function 'display-images-p) (lambda (&rest _) t)))
        (office-reader-epub-view-image))
      (should (derived-mode-p 'office-reader-epub-image-mode))
      (should (derived-mode-p 'image-mode))
      (should (eq (current-buffer) (window-buffer (selected-window))))
      (should-not enable-multibyte-characters)
      (should (equal "\x89PNG" (buffer-substring-no-properties 1 5)))
      (should (= 1 (length (window-list))))
      (office-reader-epub-image-quit)
      (should (eq book (current-buffer))))))

(ert-deftest orepv-no-picture-at-point-says-so ()
  (orep-test--require-module)
  (orepv--with-long-book
    (should-error (office-reader-epub-view-image) :type 'user-error)))

(ert-deftest orepv-double-click-and-keys-reach-the-viewer ()
  (should (eq #'office-reader-epub-mouse-view-image
              (keymap-lookup office-reader-epub-view-base-map "<double-mouse-1>")))
  (dolist (key '("+" "-" "0" "q"))
    (should (commandp (keymap-lookup office-reader-epub-image-mode-map key)))))

(provide 'office-reader-epub-views-image-test)
;;; office-reader-epub-views-image-test.el ends here
