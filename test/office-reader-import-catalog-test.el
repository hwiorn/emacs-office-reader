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

(defun oric-test--import (json)
  "Import the dump JSON and return the written commands as a list of alists."
  (let* ((dir (make-temp-file "oric" t))
         (dump (expand-file-name "dump.json" dir)))
    (unwind-protect
        (progn
          (with-temp-file dump
            (setq buffer-file-coding-system 'utf-8-unix)
            (insert json))
          (office-reader-import-write 'x dump "src" "rev" dir)
          (with-temp-buffer
            (insert-file-contents (expand-file-name "x.json" dir))
            (append (alist-get 'commands
                               (json-parse-buffer :object-type 'alist :array-type 'array
                                                  :null-object :null :false-object :false))
                    nil)))
      (delete-directory dir t))))

(ert-deftest oric-mutates-keeps-true-false-and-null ()
  (let ((cmds (oric-test--import
               "[{\"id\":\"a\",\"mutates\":true},{\"id\":\"b\",\"mutates\":false},{\"id\":\"c\",\"mutates\":null},{\"id\":\"d\"}]")))
    (should (equal (mapcar (lambda (c) (alist-get 'mutates c)) cmds)
                   '(t :false :null :null)))))

(ert-deftest oric-non-boolean-mutates-is-rejected ()
  (should-error (oric-test--import "[{\"id\":\"a\",\"mutates\":\"yes\"}]")))

(ert-deftest oric-empty-menu-falls-back-to-location ()
  (let ((cmds (oric-test--import
               "[{\"id\":\"a\",\"menu\":[],\"location\":\"Home › Font\"},{\"id\":\"b\",\"menu\":[\"View\"],\"location\":\"Other\"}]")))
    (should (equal (alist-get 'menu (nth 0 cmds)) ["Home" "Font"]))
    (should (equal (alist-get 'menu (nth 1 cmds)) ["View"]))))

(ert-deftest oric-non-string-params-or-shortcut-is-rejected ()
  (should-error (oric-test--import "[{\"id\":\"a\",\"params\":[\"x\"]}]"))
  (should-error (oric-test--import "[{\"id\":\"a\",\"params\":{\"x\":1}}]"))
  (should-error (oric-test--import "[{\"id\":\"a\",\"shortcut\":42}]"))
  (should-error (oric-test--import "[{\"id\":\"a\",\"shortcut_mac\":true}]"))
  (let ((cmd (car (oric-test--import
                   "[{\"id\":\"a\",\"params\":null,\"shortcut\":\"\",\"shortcut_other\":\"Ctrl+B\"}]"))))
    (should (eq (alist-get 'params cmd) :null))
    (should (equal (alist-get 'shortcut cmd) "Ctrl+B"))))

(ert-deftest oric-missing-id-is-reported-before-duplicates ()
  (let ((err (should-error (oric-test--import "[{\"label\":\"A\"},{\"label\":\"B\"}]"))))
    (should (string-match-p "without id" (error-message-string err)))))

(provide 'office-reader-import-catalog-test)
;;; office-reader-import-catalog-test.el ends here
