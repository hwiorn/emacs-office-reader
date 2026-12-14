;;; office-reader-cli-test.el --- Tests of tools/office-reader  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Runs the command line tool as a process (`call-process') and checks its
;; output, JSON and exit status.  Tests that need an engine skip when its
;; module is not built.  Helpers are prefixed `orc-'.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'office-reader-verify-util)

(defconst orc--tool
  (expand-file-name "../tools/office-reader" (file-name-directory (or load-file-name buffer-file-name)))
  "The command line tool.")

(defconst orc--lisp
  (expand-file-name "../lisp" (file-name-directory (or load-file-name buffer-file-name)))
  "The Lisp directory of the checkout.")

(defun orc--run (&rest args)
  "Run the tool with ARGS; return (STATUS STDOUT STDERR)."
  (let* ((stderr (make-temp-file "orc-err"))
         (process-environment (append (list (concat "OFFICE_READER_EMACS="
                                                    (expand-file-name invocation-name invocation-directory))
                                            "LC_ALL=C")
                                      process-environment))
         (coding-system-for-read 'utf-8-unix))
    (unwind-protect
        (with-temp-buffer
          (let ((status (apply #'call-process orc--tool nil (list (current-buffer) stderr) nil args)))
            (list status (buffer-string)
                  (with-temp-buffer (insert-file-contents stderr) (buffer-string)))))
      (delete-file stderr))))

(defun orc--json (&rest args)
  "Run the tool with ARGS and --json; return the parsed stdout, requiring status 0."
  (pcase-let ((`(,status ,out ,err) (apply #'orc--run (append args '("--json")))))
    (unless (eql status 0)
      (ert-fail (list "status" status "stderr" err)))
    (json-parse-string out :object-type 'plist :array-type 'list :null-object nil :false-object :false)))

(defmacro orc--with-copy (format &rest body)
  "Run BODY with `file' naming a fresh copy of FORMAT's fixture; skip without its module."
  (declare (indent 1))
  `(progn
     (orv-require ,format)
     (let* ((file (orv-copy ,format)) (dir (file-name-directory file)))
       (ignore dir)
       (unwind-protect (progn ,@body)
         (delete-directory (file-name-directory file) t)))))

(defun orc--file-text (file)
  "Contents of FILE as text."
  (with-temp-buffer (insert-file-contents file) (buffer-string)))

;;;; Usage and errors (no engine needed)

(ert-deftest orc-help-lists-subcommands ()
  (pcase-let ((`(,status ,out ,_) (orc--run "--help")))
    (should (= status 0))
    (dolist (word '("info" "text" "render" "commands" "exec" "convert" "print" "search" "annotate"
                    "org-export" "org-template" "merge" "mcp" "--json" "--server"))
      (should (string-match-p word out)))))

(ert-deftest orc-no-arguments-is-a-usage-error ()
  (pcase-let ((`(,status ,out ,_) (orc--run)))
    (should (= status 2))
    (should (string-match-p "Usage: office-reader" out))))

(ert-deftest orc-help-per-subcommand ()
  (dolist (cmd '("info" "text" "render" "commands" "exec" "convert" "print" "search" "annotate"
                 "query" "org-export" "org-template" "formats" "mcp"))
    (pcase-let ((`(,status ,out ,_) (orc--run cmd "--help")))
      (should (= status 0))
      (should (string-match-p (format "Usage: office-reader %s" cmd) out))
      (should (string-match-p "--json" out))))
  (pcase-let ((`(,_ ,out ,_) (orc--run "render" "--help")))
    (should (string-match-p "--scale" out))
    (should (string-match-p "--output" out))))

(ert-deftest orc-version ()
  (pcase-let ((`(,status ,out ,_) (orc--run "--version")))
    (should (= status 0))
    (should (string-match-p "\\`office-reader [0-9]+\\.[0-9]+" out))))

(ert-deftest orc-usage-errors-exit-2 ()
  (dolist (args '(("bogus") ("info") ("text" "--page") ("info" "x.docx" "--nope")
                  ("exec" "x.docx") ("search" "x.docx") ("render" "x.docx" "--page" "abc")
                  ("exec" "x.docx" "id" "--params" "{bad")))
    (pcase-let ((`(,status ,_ ,err) (apply #'orc--run args)))
      (ert-info ((format "%S" args))
        (should (= status 2))
        (should (string-match-p "office-reader:" err))))))

(ert-deftest orc-missing-file-exits-1-with-a-message ()
  (pcase-let ((`(,status ,out ,err) (orc--run "info" "/nonexistent/file.docx")))
    (should (= status 1))
    (should (string= out ""))
    (should (string-match-p "No such file" err)))
  (pcase-let ((`(,status ,_ ,err) (orc--run "info" "/nonexistent/file.docx" "--json")))
    (should (= status 1))
    (should (string-match-p "\"code\":\"file-not-found\"" err))))

(ert-deftest orc-missing-emacs-is-reported ()
  (let ((process-environment (cons "OFFICE_READER_EMACS=/nonexistent/emacs" process-environment)))
    (with-temp-buffer
      (should (= 127 (call-process orc--tool nil (current-buffer) nil "info" "x")))
      (should (string-match-p "cannot run" (buffer-string))))))

(ert-deftest orc-formats-need-no-document ()
  (let ((formats (orc--json "formats")))
    (should (member "word-docx" (mapcar (lambda (f) (plist-get f :id)) (plist-get formats :formats)))))
  (let ((docs (orc--json "document-formats")))
    (should (>= (length (plist-get docs :formats)) 6))
    (should (member "word" (mapcar (lambda (f) (plist-get f :format)) (plist-get docs :formats))))))

;;;; Reading

(ert-deftest orc-info-text-structure-search ()
  (orc--with-copy 'word
    (let ((info (orc--json "info" file)))
      (should (equal (plist-get info :format) "word"))
      (should (= (plist-get info :count) 8)))
    (pcase-let ((`(,status ,out ,_) (orc--run "info" file)))
      (should (= status 0))
      (should (string-match-p "^format: word$" out)))
    (pcase-let ((`(,status ,out ,_) (orc--run "text" file "--page" "1")))
      (should (= status 0))
      (should (string-prefix-p "Report Title\n" out))
      (should (string-match-p "한국어" out)))
    (should (string-match-p "Report Title" (plist-get (orc--json "text" file) :text)))
    (let ((items (plist-get (orc--json "structure" file) :items)))
      (should (equal (plist-get (car items) :title) "Summary")))
    (let ((found (orc--json "search" file "Findings")))
      (should (= (plist-get found :count) 2)))
    (should (= 2 (plist-get (orc--json "search" file "FINDINGS") :count)))
    (should (= 0 (plist-get (orc--json "search" file "FINDINGS" "--case-sensitive") :count)))
    (should (= 1 (plist-get (orc--json "search" file "Findings" "--limit" "1") :count)))
    (pcase-let ((`(,status ,out ,_) (orc--run "text" file "--page" "99")))
      (should (= status 1))
      (should (string= out "")))))

(ert-deftest orc-render-writes-a-png ()
  (orc--with-copy 'pdf
    (let* ((out (expand-file-name "page.png" dir))
           (result (orc--json "render" file "--page" "2" "--scale" "0.5" "--output" out)))
      (should (file-exists-p out))
      (should (equal (file-truename (plist-get result :file)) (file-truename out)))
      (should (= (plist-get result :page) 2))
      (with-temp-buffer
        (set-buffer-multibyte nil)
        (insert-file-contents-literally out nil 0 8)
        (should (equal (buffer-string) "\211PNG\r\n\032\n"))))
    (let ((default (expand-file-name "multipage4-1.png" dir)))
      (let ((default-directory dir)) (orc--json "render" file))
      (should (file-exists-p default)))
    (pcase-let ((`(,status ,_ ,err) (orc--run "render" file "--rotation" "45" "--output" (expand-file-name "x.png" dir))))
      (should (= status 1))
      (should (string-match-p "Rotation" err)))))

(ert-deftest orc-commands-filter ()
  (orc--with-copy 'grid
    (let ((result (orc--json "commands" file "--query" "cell.set")))
      (should (= (plist-get result :total) 1))
      (let ((cmd (car (plist-get result :commands))))
        (should (equal (plist-get cmd :id) "cell.set"))
        (should (plist-get (plist-get cmd :params) :fields))))
    (let ((result (orc--json "commands" file "--limit" "3" "--offset" "1")))
      (should (= (length (plist-get result :commands)) 3))
      (should (> (plist-get result :total) 100)))
    (should (cl-every (lambda (c) (equal (plist-get c :kind) "ui"))
                      (plist-get (orc--json "commands" file "--kind" "ui" "--limit" "10") :commands)))))

;;;; Editing

(ert-deftest orc-exec-needs-edit-and-keeps-changes-only-when-saved ()
  (orc--with-copy 'word
    (pcase-let ((`(,status ,_ ,err) (orc--run "exec" file "text.insert" "--params" "{\"text\":\"X\"}")))
      (should (= status 1))
      (should (string-match-p "changes the document" err)))
    (let ((result (orc--json "exec" file "text.insert" "--params" "{\"text\":\"UNSAVED \"}" "--edit")))
      (should (equal (plist-get (plist-get result :saved) :saved) nil))
      (should (string-match-p "--save" (plist-get result :note))))
    (should-not (string-match-p "UNSAVED" (plist-get (orc--json "text" file) :text)))
    (let ((result (orc--json "exec" file "text.insert" "--params" "{\"text\":\"SAVED \"}" "--edit" "--save")))
      (should (equal (plist-get (plist-get result :saved) :saved) t)))
    (should (string-prefix-p "SAVED Report" (plist-get (orc--json "text" file) :text)))
    (let ((copy (expand-file-name "copy.docx" dir)))
      (orc--json "exec" file "text.insert" "--params" "{\"text\":\"COPY \"}" "--edit" "--output" copy)
      (should (string-prefix-p "COPY SAVED Report" (plist-get (orc--json "text" copy) :text)))
      (should (string-prefix-p "SAVED Report" (plist-get (orc--json "text" file) :text))))))

(ert-deftest orc-exec-reads-params-from-a-file ()
  (orc--with-copy 'grid
    (let ((params (expand-file-name "p.json" dir)))
      (with-temp-file params (insert "{\"cell\":\"B2\",\"input\":\"123\"}"))
      (orc--json "exec" file "cell.set" "--params" (concat "@" params) "--edit" "--save")
      (should (equal (plist-get (plist-get (orc--json "query" file "cell" "--args" "{\"ref\":\"B2\"}") :input) nil) nil))
      (should (equal (plist-get (orc--json "query" file "cell" "--args" "{\"ref\":\"B2\"}") :input) "123")))))

(ert-deftest orc-exec-reports-missing-params ()
  (orc--with-copy 'word
    (pcase-let ((`(,status ,_ ,err) (orc--run "exec" file "text.insert" "--edit")))
      (should (= status 1))
      (should (string-match-p "needs parameters" err)))))

(ert-deftest orc-query-edit-save ()
  (orc--with-copy 'grid
    (let ((cells (orc--json "query" file "cells" "--args" "{\"range\":\"A1:B2\"}")))
      (should (equal (car (plist-get cells :values)) '("Item" "Qty"))))
    (orc--json "query" file "set-cells" "--edit" "--save"
               "--args" "{\"range\":\"D1:E1\",\"values\":[[\"7\",\"=D1*2\"]]}")
    (should (equal (car (plist-get (orc--json "query" file "cells" "--args" "{\"range\":\"D1:E1\"}") :values))
                   '("7" "14")))
    (should (member "set-cells" (mapcar (lambda (q) (plist-get q :kind))
                                        (plist-get (orc--json "queries" file) :queries))))))

(ert-deftest orc-convert-and-print ()
  (orc--with-copy 'word
    (let ((txt (expand-file-name "o.txt" dir)) (pdf (expand-file-name "o.pdf" dir)) (one (expand-file-name "one.pdf" dir)))
      (orc--json "convert" file txt)
      (should (string-match-p "Report Title" (orc--file-text txt)))
      (let ((result (orc--json "convert" file pdf)))
        (should (equal (plist-get result :format) "word-pdf")))
      (when (office-reader-module-path 'pdf)
        (orc--json "print" file one "--pages" "1")
        (should (< (file-attribute-size (file-attributes one)) (file-attribute-size (file-attributes pdf)))))
      (pcase-let ((`(,status ,_ ,err) (orc--run "convert" file (expand-file-name "o.zzz" dir))))
        (should (= status 1))
        (should (string-match-p "No word format writes" err)))
      (let ((png (orc--json "convert" file (expand-file-name "pg.png" dir) "--options" "{\"pages\":\"1-2\"}")))
        (should (= 2 (length (plist-get png :files))))))))

(ert-deftest orc-annotate-sidecar ()
  (orc--with-copy 'word
    (should (= 0 (plist-get (orc--json "annotate" file) :count)))
    (let ((added (orc--json "annotate" file "--page" "1" "--quote" "Report" "--note" "look here")))
      (should (equal (plist-get added :note) "look here")))
    (let ((listing (orc--json "annotate" file "--list")))
      (should (= 1 (plist-get listing :count)))
      (should (equal (plist-get (car (plist-get listing :annotations)) :quote) "Report")))))

(ert-deftest orc-encrypted-pdf-password ()
  (orc--with-copy 'pdf
    (let ((locked (expand-file-name "locked.pdf" dir)))
      (orc--json "convert" file locked "--format" "pdf-encrypted" "--options" "{\"open-password\":\"pw1\"}")
      (pcase-let ((`(,status ,_ ,err) (orc--run "info" locked "--json")))
        (should (= status 1))
        (should (string-match-p "password" err)))
      (should (= 4 (plist-get (orc--json "info" locked "--password" "pw1") :count))))))

;;;; Org

(ert-deftest orc-org-export-and-template ()
  (orv-require 'word)
  (let* ((dir (make-temp-file "orc-org" t)) (org (expand-file-name "d.org" dir)))
    (unwind-protect
        (progn
          (with-temp-file org (insert "* Title\nThe body.\n"))
          (let ((out (expand-file-name "result.docx" dir)))
            (orc--json "org-export" org "docx" "--output" out)
            (should (string-match-p "The body" (plist-get (orc--json "text" out) :text))))
          (pcase-let ((`(,status ,_ ,err) (orc--run "org-export" org "nope")))
            (should (= status 1))
            (should (string-match-p "Unknown Org export format" err)))
          (pcase-let ((`(,status ,_ ,err) (orc--run "merge" org "--dry-run")))
            (should (= status 1))
            (should (string-match-p "no #\\+TEMPLATE" err))))
      (delete-directory dir t))))

;;;; A running Emacs

(ert-deftest orc-server-mode-works-on-the-open-documents-of-a-running-emacs ()
  (orv-require 'word)
  (let ((client (executable-find "emacsclient")))
    (unless client (ert-skip "emacsclient is not installed"))
    (let* ((name (format "orc-test-%d" (emacs-pid)))
           (file (orv-copy 'word))
           (lisp orc--lisp)
           (proc (make-process :name name :buffer nil :noquery t :connection-type 'pipe
                               :command (list (expand-file-name invocation-name invocation-directory)
                                              (concat "--fg-daemon=" name) "-Q" "-L" lisp
                                              "--eval" (format "(progn (require 'office-reader) (find-file-noselect %S))" file)))))
      (unwind-protect
          (progn
            (cl-loop repeat 100
                     until (eql 0 (call-process client nil nil nil "-s" name "--eval" "t"))
                     do (sleep-for 0.2))
            (let ((info (orc--json "info" file "--server" name)))
              (should (equal (plist-get info :format) "word")))
            (let ((buffers (orc--json "info" "--buffer" (file-name-nondirectory file) "--server" name)))
              (should (equal (plist-get buffers :file) file)))
            (let ((found (orc--json "search" "--buffer" (file-name-nondirectory file) "--server" name "Findings")))
              (should (= 2 (plist-get found :count))))
            (pcase-let ((`(,status ,_ ,err) (orc--run "info" file "--server" "no-such-server-xyz")))
              (should (= status 1))
              (should (string-match-p "emacsclient" err))))
        (ignore-errors (call-process client nil nil nil "-s" name "--eval" "(kill-emacs)"))
        (when (process-live-p proc) (delete-process proc))
        (delete-directory (file-name-directory file) t)))))

(provide 'office-reader-cli-test)
;;; office-reader-cli-test.el ends here
