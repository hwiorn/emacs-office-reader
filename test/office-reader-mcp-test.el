;;; office-reader-mcp-test.el --- Tests of the MCP server  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Starts `tools/office-reader mcp' as a process and speaks JSON-RPC to it
;; over stdio.  Tests that need an engine skip when its module is not built.
;; Helpers are prefixed `orm-'.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'office-reader-verify-util)

(defconst orm--tool
  (expand-file-name "../tools/office-reader" (file-name-directory (or load-file-name buffer-file-name)))
  "The command line tool that starts the server.")

(cl-defstruct (orm--server (:constructor orm--server-make)) process (pending "") (next-id 0) stderr)

(defun orm--start ()
  "Start the server and return its struct."
  (let* ((server (orm--server-make))
         (process-environment (append (list (concat "OFFICE_READER_EMACS="
                                                    (expand-file-name invocation-name invocation-directory)))
                                      process-environment))
         (stderr (generate-new-buffer " *orm-stderr*")))
    (setf (orm--server-stderr server) stderr
          (orm--server-process server)
          (make-process :name "orm-server" :buffer nil :noquery t :connection-type 'pipe
                        :coding 'utf-8-unix
                        :command (list orm--tool "mcp")
                        :stderr stderr
                        :filter (lambda (_proc string)
                                  (setf (orm--server-pending server) (concat (orm--server-pending server) string)))))
    server))

(defun orm--stop (server)
  "Close SERVER's stdin, wait for it to exit and return its exit status."
  (let ((process (orm--server-process server)))
    (when (process-live-p process) (process-send-eof process))
    (cl-loop repeat 150 while (process-live-p process) do (accept-process-output process 0.1))
    (when (process-live-p process) (delete-process process))
    (prog1 (process-exit-status process)
      (kill-buffer (orm--server-stderr server)))))

(defun orm--send-raw (server line)
  "Send LINE (a string) to SERVER."
  (process-send-string (orm--server-process server) (concat line "\n")))

(defun orm--send (server message)
  "Send the plist or vector MESSAGE to SERVER as JSON."
  (orm--send-raw server (json-serialize message :null-object :null :false-object :false)))

(defun orm--read (server &optional timeout)
  "The next message SERVER sent, parsed; nil after TIMEOUT seconds (default 60)."
  (let ((deadline (+ (float-time) (or timeout 60))))
    (while (and (not (string-match-p "\n" (orm--server-pending server)))
                (< (float-time) deadline)
                (process-live-p (orm--server-process server)))
      (accept-process-output (orm--server-process server) 0.1))
    (when (string-match "\n" (orm--server-pending server))
      (let ((line (substring (orm--server-pending server) 0 (match-beginning 0))))
        (setf (orm--server-pending server) (substring (orm--server-pending server) (match-end 0)))
        (json-parse-string line :object-type 'plist :array-type 'list :null-object nil :false-object nil)))))

(defun orm--rpc (server method &optional params)
  "Send request METHOD with PARAMS to SERVER; return the response."
  (let ((id (cl-incf (orm--server-next-id server))))
    (orm--send server (append (list :jsonrpc "2.0" :id id :method method)
                              (and params (list :params params))))
    (let ((response (orm--read server)))
      (should (equal (plist-get response :id) id))
      response)))

(defun orm--initialize (server)
  "Do the initialize handshake with SERVER; return the result."
  (prog1 (plist-get (orm--rpc server "initialize"
                              (list :protocolVersion "2025-06-18" :capabilities (make-hash-table)
                                    :clientInfo (list :name "test" :version "1")))
                    :result)
    (orm--send server (list :jsonrpc "2.0" :method "notifications/initialized"))))

(defmacro orm--with-server (&rest body)
  "Run BODY with `server' a started, initialized server; stop it afterwards."
  (declare (indent 0))
  `(let ((server (orm--start)))
     (unwind-protect (progn (orm--initialize server) ,@body)
       (orm--stop server))))

(defun orm--call (server name &optional arguments)
  "Call tool NAME with ARGUMENTS on SERVER; return the tools/call result (or the error response)."
  (let ((response (orm--rpc server "tools/call" (list :name name :arguments (or arguments (make-hash-table))))))
    (or (plist-get response :result) response)))

(defun orm--text (result)
  "The text of the first text content item of tool RESULT."
  (plist-get (cl-find "text" (plist-get result :content) :key (lambda (c) (plist-get c :type)) :test #'equal)
             :text))

(defun orm--data (result)
  "The JSON a successful tool RESULT carries, parsed from its text."
  (should-not (plist-get result :isError))
  (json-parse-string (orm--text result) :object-type 'plist :array-type 'list :null-object nil :false-object nil))

(defun orm--ok (server name &optional arguments)
  "Call NAME and return its parsed data, requiring success."
  (let ((result (orm--call server name arguments)))
    (when (plist-get result :isError)
      (ert-fail (list "tool failed" name (orm--text result))))
    (orm--data result)))

;;;; Protocol

(ert-deftest orm-initialize-negotiates-the-version ()
  (let ((server (orm--start)))
    (unwind-protect
        (let ((result (orm--initialize server)))
          (should (equal (plist-get result :protocolVersion) "2025-06-18"))
          (should (equal (plist-get (plist-get result :serverInfo) :name) "office-reader"))
          (should (plist-member (plist-get result :capabilities) :tools))
          (should (plist-member (plist-get result :capabilities) :resources))
          (should (stringp (plist-get result :instructions))))
      (should (= 0 (orm--stop server))))
    (dolist (case '(("2024-11-05" "2024-11-05") ("2025-03-26" "2025-03-26") ("1999-01-01" "2025-06-18")))
      (let ((server (orm--start)))
        (unwind-protect
            (should (equal (plist-get (plist-get (orm--rpc server "initialize" (list :protocolVersion (car case))) :result)
                                      :protocolVersion)
                           (cadr case)))
          (orm--stop server))))))

(ert-deftest orm-ping-and-unknown-methods ()
  (orm--with-server
    (let ((response (orm--rpc server "ping")))
      (should (null (plist-get response :error)))
      (should (plist-member response :result)))
    (let ((response (orm--rpc server "no/such/method")))
      (should (= (plist-get (plist-get response :error) :code) -32601)))))

(ert-deftest orm-malformed-input ()
  (orm--with-server
    (orm--send-raw server "this is not json")
    (let ((response (orm--read server)))
      (should (= (plist-get (plist-get response :error) :code) -32700))
      (should (null (plist-get response :id))))
    (orm--send server (list :jsonrpc "2.0" :id 7))
    (should (= (plist-get (plist-get (orm--read server) :error) :code) -32600))
    (orm--send-raw server "[]")
    (should (= (plist-get (plist-get (orm--read server) :error) :code) -32600))
    (orm--send-raw server "")
    (should (equal (plist-get (orm--rpc server "ping") :error) nil))))

(ert-deftest orm-notifications-get-no-response ()
  (orm--with-server
    (orm--send server (list :jsonrpc "2.0" :method "notifications/initialized"))
    (orm--send server (list :jsonrpc "2.0" :method "notifications/cancelled" :params (list :requestId 99)))
    (orm--send server (list :jsonrpc "2.0" :method "unknown/notification"))
    (let ((response (orm--rpc server "ping")))
      (should (plist-member response :result)))))

(ert-deftest orm-batch-requests ()
  (orm--with-server
    (orm--send-raw server "[{\"jsonrpc\":\"2.0\",\"id\":101,\"method\":\"ping\"},{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"},{\"jsonrpc\":\"2.0\",\"id\":102,\"method\":\"nope\"}]")
    (let ((responses (orm--read server)))
      (should (= (length responses) 2))
      (should (equal (plist-get (car responses) :id) 101))
      (should (= (plist-get (plist-get (cadr responses) :error) :code) -32601)))))

(ert-deftest orm-stdin-eof-ends-the-server ()
  (let ((server (orm--start)))
    (orm--initialize server)
    (should (= 0 (orm--stop server)))))

;;;; Tools

(ert-deftest orm-tools-list ()
  (orm--with-server
    (let* ((tools (plist-get (plist-get (orm--rpc server "tools/list") :result) :tools))
           (names (mapcar (lambda (tool) (plist-get tool :name)) tools)))
      (dolist (name '("open_document" "close_document" "list_documents" "document_info" "get_text" "get_structure"
                      "render" "search" "list_commands" "execute_command" "undo" "redo" "history" "save" "save_as"
                      "export" "list_formats" "annotations" "annotate" "query" "list_queries" "org_export"
                      "org_template" "print_pdf" "set_edit_mode" "list_document_formats"))
        (should (member name names)))
      (should (= (length names) (length (delete-dups (copy-sequence names)))))
      (dolist (tool tools)
        (ert-info ((plist-get tool :name))
          (should (stringp (plist-get tool :description)))
          (let ((schema (plist-get tool :inputSchema)))
            (should (equal (plist-get schema :type) "object"))
            (should (plist-member schema :properties))
            (dolist (required (plist-get schema :required))
              (should (plist-member (plist-get schema :properties) (intern (concat ":" required)))))))))))

(ert-deftest orm-tool-input-schemas-describe-the-arguments ()
  (orm--with-server
    (let* ((tools (plist-get (plist-get (orm--rpc server "tools/list") :result) :tools))
           (render (cl-find "render" tools :key (lambda (tool) (plist-get tool :name)) :test #'equal))
           (props (plist-get (plist-get render :inputSchema) :properties)))
      (should (equal (plist-get (plist-get props :scale) :type) "number"))
      (should (equal (plist-get (plist-get props :page) :type) "integer"))
      (should (equal (plist-get (plist-get props :dark) :type) "boolean"))
      (should (equal (plist-get (plist-get render :inputSchema) :required) '("handle")))
      (should (equal (plist-get (plist-get render :annotations) :readOnlyHint) nil)))))

(ert-deftest orm-unknown-tool-and-bad-arguments ()
  (orm--with-server
    (let ((response (orm--call server "no_such_tool")))
      (should (= (plist-get (plist-get response :error) :code) -32602)))
    (let ((response (orm--rpc server "tools/call" (list :name "get_text" :arguments [1 2]))))
      (should (= (plist-get (plist-get response :error) :code) -32602)))
    (let ((result (orm--call server "get_text" (list :handle "h1" :page "x"))))
      (should (plist-get result :isError))
      (should (string-match-p "invalid-params" (orm--text result)))
      (should (string-match-p "page" (orm--text result))))
    (let ((result (orm--call server "get_text" (list :page 1))))
      (should (plist-get result :isError))
      (should (string-match-p "needs the argument handle" (orm--text result))))
    (let ((result (orm--call server "get_text" (list :handle "h1" :bogus 1))))
      (should (plist-get result :isError))
      (should (string-match-p "no argument bogus" (orm--text result))))
    (let ((result (orm--call server "get_text" (list :handle "h404"))))
      (should (plist-get result :isError))
      (should (equal (plist-get (plist-get result :structuredContent) :code) "no-such-handle")))
    (let ((result (orm--call server "open_document" (list :file "/nonexistent/file.docx"))))
      (should (plist-get result :isError))
      (should (equal (plist-get (plist-get result :structuredContent) :code) "file-not-found")))))

(ert-deftest orm-open-read-and-close ()
  (orv-require 'word)
  (let ((file (orv-copy 'word)))
    (unwind-protect
        (orm--with-server
          (let* ((opened (orm--ok server "open_document" (list :file file)))
                 (h (plist-get opened :handle)))
            (should (equal (plist-get opened :format) "word"))
            (should (equal (plist-get opened :edit) nil))
            (should (equal (plist-get (orm--ok server "document_info" (list :handle h)) :count) 8))
            (should (string-prefix-p "Report Title" (plist-get (orm--ok server "get_text" (list :handle h :page 1)) :text)))
            (should (string-match-p "한국어" (plist-get (orm--ok server "get_text" (list :handle h)) :text)))
            (should (equal (plist-get (car (plist-get (orm--ok server "get_structure" (list :handle h)) :items)) :title)
                           "Summary"))
            (should (= 2 (plist-get (orm--ok server "search" (list :handle h :query "Findings")) :count)))
            (let ((listing (orm--ok server "list_documents")))
              (should (= 1 (length (plist-get listing :documents)))))
            (should (equal (plist-get (orm--ok server "close_document" (list :handle h)) :closed) h))
            (should (= 0 (length (plist-get (orm--ok server "list_documents") :documents))))))
      (delete-directory (file-name-directory file) t))))

(ert-deftest orm-render-returns-image-content ()
  (orv-require 'pdf)
  (let ((file (orv-copy 'pdf)))
    (unwind-protect
        (orm--with-server
          (let* ((h (plist-get (orm--ok server "open_document" (list :file file)) :handle))
                 (result (orm--call server "render" (list :handle h :page 1 :scale 0.5)))
                 (image (cl-find "image" (plist-get result :content) :key (lambda (c) (plist-get c :type)) :test #'equal)))
            (should-not (plist-get result :isError))
            (should (equal (plist-get image :mimeType) "image/png"))
            (let ((bytes (base64-decode-string (plist-get image :data))))
              (should (string-prefix-p "\211PNG" bytes))
              (should (> (length bytes) 1000)))
            (let ((data (orm--data result)))
              (should-not (plist-member data :data))
              (should (> (plist-get data :width) 100))))
          (let* ((h (plist-get (car (plist-get (orm--ok server "list_documents") :documents)) :handle))
                 (out (expand-file-name "r.png" (file-name-directory file)))
                 (result (orm--call server "render" (list :handle h :output out))))
            (should-not (cl-find "image" (plist-get result :content) :key (lambda (c) (plist-get c :type)) :test #'equal))
            (should (file-exists-p out))))
      (delete-directory (file-name-directory file) t))))

(ert-deftest orm-commands-and-read-only-protection ()
  (orv-require 'word)
  (let ((file (orv-copy 'word)))
    (unwind-protect
        (orm--with-server
          (let* ((h (plist-get (orm--ok server "open_document" (list :file file)) :handle))
                 (listing (orm--ok server "list_commands" (list :handle h :query "text.insert"))))
            (should (= 2 (plist-get listing :total)))
            (should (plist-get (plist-get (cl-find "text.insert" (plist-get listing :commands)
                                                   :key (lambda (c) (plist-get c :id)) :test #'equal)
                                          :params)
                               :fields))
            (let ((result (orm--call server "execute_command"
                                     (list :handle h :command "text.insert" :params (list :text "x")))))
              (should (plist-get result :isError))
              (should (equal (plist-get (plist-get result :structuredContent) :code) "read-only")))
            (let ((result (orm--call server "save" (list :handle h))))
              (should (plist-get result :isError)))
            (should (equal (plist-get (orm--ok server "document_info" (list :handle h)) :dirty) nil))
            (let ((paged (orm--ok server "list_commands" (list :handle h :limit 4))))
              (should (= 4 (length (plist-get paged :commands)))))))
      (delete-directory (file-name-directory file) t))))

(ert-deftest orm-edit-save-reopen-docx ()
  (orv-require 'word)
  (let ((file (orv-copy 'word)))
    (unwind-protect
        (orm--with-server
          (let ((h (plist-get (orm--ok server "open_document" (list :file file :edit t)) :handle)))
            (let ((result (orm--ok server "execute_command"
                                   (list :handle h :command "text.insert" :params (list :text "MCP EDIT ")))))
              (should (equal (plist-get result :dirty) t)))
            (should (string-prefix-p "MCP EDIT Report" (plist-get (orm--ok server "get_text" (list :handle h :page 1)) :text)))
            (should (equal (plist-get (orm--ok server "history" (list :handle h)) :undo) '("Typing")))
            (orm--ok server "undo" (list :handle h))
            (should (string-prefix-p "Report Title" (plist-get (orm--ok server "get_text" (list :handle h :page 1)) :text)))
            (orm--ok server "redo" (list :handle h))
            (let ((closing (orm--call server "close_document" (list :handle h))))
              (should (plist-get closing :isError)))
            (should (equal (plist-get (orm--ok server "save" (list :handle h)) :saved) t))
            (orm--ok server "close_document" (list :handle h))
            (let ((h2 (plist-get (orm--ok server "open_document" (list :file file)) :handle)))
              (should (string-prefix-p "MCP EDIT Report" (plist-get (orm--ok server "get_text" (list :handle h2 :page 1)) :text))))))
      (delete-directory (file-name-directory file) t))))

(ert-deftest orm-edit-save-reopen-xlsx ()
  (orv-require 'grid)
  (let ((file (orv-copy 'grid)))
    (unwind-protect
        (orm--with-server
          (let ((h (plist-get (orm--ok server "open_document" (list :file file)) :handle)))
            (let ((result (orm--call server "execute_command"
                                     (list :handle h :command "cell.set" :params (list :cell "A2" :input "no")))))
              (should (plist-get result :isError)))
            (orm--ok server "set_edit_mode" (list :handle h))
            (orm--ok server "execute_command" (list :handle h :command "cell.set" :params (list :cell "A2" :input "mcp cell")))
            (orm--ok server "query" (list :handle h :kind "set-cells"
                                          :args (list :range "D1:E1" :values [["5" "=D1+1"]])))
            (orm--ok server "save" (list :handle h))
            (orm--ok server "close_document" (list :handle h))
            (let* ((h2 (plist-get (orm--ok server "open_document" (list :file file)) :handle))
                   (cells (orm--ok server "query" (list :handle h2 :kind "cells" :args (list :range "A2:A2"))))
                   (more (orm--ok server "query" (list :handle h2 :kind "cells" :args (list :range "D1:E1")))))
              (should (equal (car (plist-get cells :values)) '("mcp cell")))
              (should (equal (car (plist-get more :values)) '("5" "6")))
              (should (equal (car (plist-get more :inputs)) '("5" "=D1+1"))))))
      (delete-directory (file-name-directory file) t))))

(ert-deftest orm-export-save-as-and-formats ()
  (orv-require 'word)
  (let ((file (orv-copy 'word)))
    (unwind-protect
        (orm--with-server
          (let* ((h (plist-get (orm--ok server "open_document" (list :file file)) :handle))
                 (dir (file-name-directory file))
                 (formats (orm--ok server "list_formats" (list :handle h))))
            (should (member "word-pdf" (mapcar (lambda (f) (plist-get f :id)) (plist-get formats :formats))))
            (should (cl-every (lambda (f) (equal (plist-get f :format) "word")) (plist-get formats :formats)))
            (orm--ok server "export" (list :handle h :file (expand-file-name "o.pdf" dir)))
            (should (file-exists-p (expand-file-name "o.pdf" dir)))
            (orm--ok server "save_as" (list :handle h :file (expand-file-name "o.odt" dir)))
            (should (file-exists-p (expand-file-name "o.odt" dir)))
            (orm--ok server "print_pdf" (list :handle h :file (expand-file-name "p-all.pdf" dir)))
            (should (file-exists-p (expand-file-name "p-all.pdf" dir)))
            (when (office-reader-module-path 'pdf)
              (orm--ok server "print_pdf" (list :handle h :file (expand-file-name "p.pdf" dir) :pages "1"))
              (should (file-exists-p (expand-file-name "p.pdf" dir))))
            (let ((result (orm--call server "export" (list :handle h :file (expand-file-name "o.zzz" dir)))))
              (should (plist-get result :isError)))
            (should (>= (length (plist-get (orm--ok server "list_document_formats") :formats)) 6))))
      (delete-directory (file-name-directory file) t))))

(ert-deftest orm-annotations-and-queries ()
  (orv-require 'deck)
  (let ((file (orv-copy 'deck)))
    (unwind-protect
        (orm--with-server
          (let ((h (plist-get (orm--ok server "open_document" (list :file file)) :handle)))
            (should (member "slides" (mapcar (lambda (q) (plist-get q :kind))
                                             (plist-get (orm--ok server "list_queries" (list :handle h)) :queries))))
            (should (= 8 (length (plist-get (orm--ok server "query" (list :handle h :kind "slides")) :slides))))
            (orm--ok server "annotate" (list :handle h :slide 2 :note "check this"))
            (let ((listing (orm--ok server "annotations" (list :handle h))))
              (should (= 1 (plist-get listing :count))))))
      (delete-directory (file-name-directory file) t))))

(ert-deftest orm-org-tools ()
  (orv-require 'word)
  (let* ((dir (make-temp-file "orm-org" t)) (org (expand-file-name "d.org" dir)))
    (unwind-protect
        (orm--with-server
          (with-temp-file org (insert "* Title\nMCP body text.\n"))
          (let ((out (expand-file-name "d.docx" dir)))
            (orm--ok server "org_export" (list :source org :format "docx" :output out))
            (should (file-exists-p out)))
          (let ((result (orm--call server "org_template" (list :source org :dry_run t))))
            (should (plist-get result :isError))))
      (delete-directory dir t))))

;;;; Resources

(ert-deftest orm-resources ()
  (orv-require 'word)
  (let ((file (orv-copy 'word)))
    (unwind-protect
        (orm--with-server
          (should (null (plist-get (plist-get (orm--rpc server "resources/list") :result) :resources)))
          (let* ((h (plist-get (orm--ok server "open_document" (list :file file)) :handle))
                 (resources (plist-get (plist-get (orm--rpc server "resources/list") :result) :resources))
                 (uris (mapcar (lambda (r) (plist-get r :uri)) resources)))
            (should (member (format "office-reader://document/%s/text" h) uris))
            (should (member (format "office-reader://document/%s/structure" h) uris))
            (let* ((read (orm--rpc server "resources/read" (list :uri (format "office-reader://document/%s/text" h))))
                   (content (car (plist-get (plist-get read :result) :contents))))
              (should (equal (plist-get content :mimeType) "text/plain"))
              (should (string-match-p "Report Title" (plist-get content :text))))
            (let* ((read (orm--rpc server "resources/read" (list :uri (format "office-reader://document/%s/structure" h))))
                   (content (car (plist-get (plist-get read :result) :contents)))
                   (parsed (json-parse-string (plist-get content :text) :object-type 'plist :array-type 'list)))
              (should (equal (plist-get (car (plist-get parsed :items)) :title) "Summary")))
            (should (= -32002 (plist-get (plist-get (orm--rpc server "resources/read" (list :uri "office-reader://document/h99/text")) :error) :code)))
            (should (= -32002 (plist-get (plist-get (orm--rpc server "resources/read" (list :uri "file:///etc/passwd")) :error) :code)))
            (should (= -32602 (plist-get (plist-get (orm--rpc server "resources/read" (list :nothing 1)) :error) :code)))
            (should (plist-get (plist-get (orm--rpc server "resources/templates/list") :result) :resourceTemplates))))
      (delete-directory (file-name-directory file) t))))

(ert-deftest orm-unicode-round-trip ()
  (orv-require 'hwp)
  (let ((file (orv-copy 'hwp)))
    (unwind-protect
        (orm--with-server
          (let* ((h (plist-get (orm--ok server "open_document" (list :file file)) :handle))
                 (found (orm--ok server "search" (list :handle h :query "한글 텍스트" :limit 2))))
            (should (= 2 (plist-get found :count)))
            (should (string-match-p "한글" (plist-get (car (plist-get found :matches)) :text)))))
      (delete-directory (file-name-directory file) t))))

(ert-deftest orm-explicit-null-optional-argument-is-accepted ()
  (orv-require 'word)
  (let ((file (orv-copy 'word)))
    (unwind-protect
        (orm--with-server
          (let ((result (orm--call server "open_document" (list :file file :password :null))))
            (should-not (plist-get result :isError))
            (should (stringp (plist-get (plist-get result :structuredContent) :handle)))))
      (delete-directory (file-name-directory file) t))))

(provide 'office-reader-mcp-test)
;;; office-reader-mcp-test.el ends here
