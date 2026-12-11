;;; office-reader-import-catalog-test.el --- Tests for the catalog importer  -*- lexical-binding: t; -*-

(require 'ert)
(load (expand-file-name "../tools/import-engine-catalog.el"
                        (file-name-directory (or load-file-name buffer-file-name)))
      nil t)

(ert-deftest oric-non-ascii-labels-survive-import ()
  (let* ((dir (make-temp-file "oric" t))
         (dump (expand-file-name "dump.json" dir)))
    (unwind-protect
        (progn
          (with-temp-file dump
            (setq buffer-file-coding-system 'utf-8-unix)
            (insert "[{\"id\":\"file.open\",\"label\":\"Open… 열기\",\"menu\":[\"File\"],\"shortcut_mac\":\"⌘O\"}]"))
          (should (= 1 (office-reader-import-write 'x dump "src" "rev" dir)))
          (let ((text (with-temp-buffer
                        (insert-file-contents (expand-file-name "x.json" dir))
                        (buffer-string))))
            (should (string-match-p "\"Open… 열기\"" text))
            (should (string-match-p "\"⌘O\"" text))
            (should-not (string-match-p "\\\\[0-7][0-7][0-7]" text))))
      (delete-directory dir t))))

(ert-deftest oric-duplicate-ids-are-rejected ()
  (let* ((dir (make-temp-file "oric" t))
         (dump (expand-file-name "dump.json" dir)))
    (unwind-protect
        (progn
          (with-temp-file dump
            (insert "[{\"id\":\"a\",\"label\":\"A\"},{\"id\":\"a\",\"label\":\"B\"}]"))
          (should-error (office-reader-import-write 'x dump "src" "rev" dir)))
      (delete-directory dir t))))

(provide 'office-reader-import-catalog-test)
;;; office-reader-import-catalog-test.el ends here
