;;; mkmulti.el --- Regenerate test/fixtures/hwp/multipage3.hwpx  -*- lexical-binding: t; -*-

;; emacs --batch -Q -L lisp -L test -l test/fixtures/hwp/mkmulti.el
;;
;; Copies sample.hwpx, types 120 numbered paragraphs through the engine and
;; saves the result: a 3-page HWPX for the position and navigation tests.

(require 'office-reader-verify-util)
(require 'office-reader-hwp)
(office-reader-require-module 'hwp)
(let* ((dir (file-name-directory load-file-name))
       (out (expand-file-name "multipage3.hwpx" dir)))
  (copy-file (expand-file-name "sample.hwpx" dir) out t)
  (orv-visiting out
    (office-reader-toggle-read-only)
    (dotimes (i 120)
      (office-reader-insert-text (format "Line %d 한글 텍스트" i))
      (orv-keys "RET"))
    (save-buffer)
    (message "%s: %d pages" out office-reader--page-count)))
