;;; office-reader-epub-views-util.el --- Helpers of the EPUB reading-comfort tests  -*- lexical-binding: t; -*-

;; The long book fixture and its macro, shared by the office-reader-epub-views-*
;; tests.  Not a test file itself, so `make test-elisp' does not load it twice.

(require 'ert)
(require 'office-reader-epub)
(require 'office-reader-epub-test)

(defmacro orepv--with-long-book (&rest body)
  "Visit a copy of long.epub with fresh places and settings, then run BODY."
  (declare (indent 0))
  `(let ((office-reader-epub-settings-file (make-temp-file "orepv-settings" nil ".eld")))
     (unwind-protect
         (orep-test--with-places
           (orep-test--visiting (orep-test--copy "long.epub") ,@body))
       (delete-file office-reader-epub-settings-file))))

(provide 'office-reader-epub-views-util)
;;; office-reader-epub-views-util.el ends here
