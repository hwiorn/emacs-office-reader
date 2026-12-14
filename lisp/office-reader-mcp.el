;;; office-reader-mcp.el --- MCP server for office documents  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; A Model Context Protocol server (JSON-RPC 2.0, one message per line on
;; stdin and stdout) for `emacs --batch'.  Start it with
;;
;;   tools/office-reader mcp
;;
;; The tools are the operations of `office-reader-ops'; each open document is
;; also a resource (office-reader://document/ID/text and /structure).  The
;; server keeps the table of open documents for the life of the process.
;; With `office-reader-mcp-bridge' set (tools/office-reader mcp --server) every
;; call is forwarded to a running Emacs through emacsclient instead, so the
;; assistant works on the user's own session.
;;
;; Diagnostics go to stderr; stdout carries protocol messages only.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'json)
(require 'office-reader-ops)

(defconst office-reader-mcp-protocol-versions '("2025-06-18" "2025-03-26" "2024-11-05")
  "Protocol versions the server speaks, the newest first.")

(defvar office-reader-mcp-bridge nil
  "Non-nil forwards tool calls to a running Emacs; see `office-reader-ops-call-remote'.")

(defconst office-reader-mcp--instructions
  "Office documents (docx, xlsx, pptx, pdf, hwp, epub ...). Call open_document first and pass the returned handle to the other tools. Documents are read-only until open_document edit=true or set_edit_mode; changes stay in memory until save, save_as or export. list_commands finds editing commands, execute_command runs one."
  "Text sent to the client at initialization.")

(defvar office-reader-mcp--cancelled (make-hash-table :test #'equal)
  "Ids of requests the client cancelled.")

;;;; Output

(defun office-reader-mcp--send (message)
  "Write the JSON-RPC MESSAGE (a plist or vector of plists) to stdout as one line."
  (let* ((json (json-serialize message :null-object nil :false-object :false))
         (bytes (if (multibyte-string-p json) (encode-coding-string json 'utf-8-unix) json)))
    (send-string-to-terminal (concat bytes "\n"))))

(defun office-reader-mcp--send-response (response)
  "Send RESPONSE; when it cannot be encoded, answer its request with an internal error instead."
  (condition-case err
      (office-reader-mcp--send response)
    (error
     (message "office-reader-mcp: cannot encode a response: %s" (error-message-string err))
     (unless (vectorp response)
       (office-reader-mcp--send
        (list :jsonrpc "2.0" :id (plist-get response :id)
              :error (list :code -32603 :message "The result could not be encoded as JSON")))))))

(defun office-reader-mcp--result (id result)
  "A JSON-RPC success response for ID."
  (list :jsonrpc "2.0" :id id :result result))

(defun office-reader-mcp--error (id code message &optional data)
  "A JSON-RPC error response for ID with CODE and MESSAGE."
  (list :jsonrpc "2.0" :id id
        :error (append (list :code code :message message) (and data (list :data data)))))

(define-error 'office-reader-mcp-protocol "MCP protocol error")

(defun office-reader-mcp--protocol-error (code message)
  "Signal a JSON-RPC error with CODE and MESSAGE."
  (signal 'office-reader-mcp-protocol (list code message)))

;;;; Operations, local or bridged

(defun office-reader-mcp--op (name args)
  "Run operation NAME with ARGS here or in the bridged Emacs."
  (if office-reader-mcp-bridge
      (office-reader-ops-call-remote name args)
    (office-reader-ops-call name args)))

;;;; Tools

(defun office-reader-mcp--tool-result (name result)
  "The tools/call result for the successful RESULT of tool NAME."
  (let* ((data (plist-get result :data))
         (mime (plist-get result :mime))
         (text-result (if data
                          (cl-loop for (k v) on result by #'cddr unless (eq k :data) append (list k v))
                        result))
         (json-result (office-reader-api-json text-result))
         (structured (if (or (null json-result) (office-reader-api--plist-p json-result))
                         json-result
                       (list :value json-result))))
    (ignore name)
    (append (list :content
                  (vconcat
                   (and data (list (list :type "image" :data data :mimeType (or mime "image/png"))))
                   (list (list :type "text" :text (office-reader-ops-encode-json text-result))))
                  :isError :false)
            (and structured (list :structuredContent structured)))))

(defun office-reader-mcp--tool-failure (err)
  "The tools/call result for a failed tool call; ERR is the error object."
  (let ((plist (office-reader-api-error-plist err)))
    (list :content (vector (list :type "text"
                                 :text (format "Error [%s]: %s" (plist-get plist :code) (plist-get plist :message))))
          :isError t
          :structuredContent (office-reader-api-json plist))))

(defun office-reader-mcp--call-tool (params)
  "Handle tools/call with PARAMS."
  (let* ((name (plist-get params :name))
         (raw-args (plist-get params :arguments))
         (arguments (if (eq raw-args :null) nil raw-args)))
    (unless (stringp name)
      (office-reader-mcp--protocol-error -32602 "tools/call needs a tool name"))
    (unless (assoc name office-reader-ops--table)
      (office-reader-mcp--protocol-error -32602 (format "Unknown tool: %s" name)))
    (unless (or (null arguments) (office-reader-api--plist-p arguments))
      (office-reader-mcp--protocol-error -32602 "arguments must be an object"))
    (condition-case err
        (office-reader-mcp--tool-result name (office-reader-mcp--op name arguments))
      (office-reader-api-error (office-reader-mcp--tool-failure err))
      (error (office-reader-mcp--tool-failure err)))))

;;;; Resources

(defconst office-reader-mcp--uri-regexp
  "\\`office-reader://document/\\([^/]+\\)/\\(text\\|structure\\)\\'"
  "The URI of a document resource: handle and kind.")

(defun office-reader-mcp--list-resources ()
  "Handle resources/list."
  (let ((docs (plist-get (office-reader-mcp--op "list_documents" nil) :documents)))
    (list :resources
          (vconcat
           (cl-loop for doc across (vconcat docs)
                    for id = (plist-get doc :handle)
                    for name = (file-name-nondirectory (or (plist-get doc :file) id))
                    append (list (list :uri (format "office-reader://document/%s/text" id)
                                       :name (format "%s (text)" name) :mimeType "text/plain"
                                       :description (format "Plain text of %s" name))
                                 (list :uri (format "office-reader://document/%s/structure" id)
                                       :name (format "%s (structure)" name) :mimeType "application/json"
                                       :description (format "Outline of %s" name))))))))

(defun office-reader-mcp--read-resource (params)
  "Handle resources/read with PARAMS."
  (let ((uri (plist-get params :uri)))
    (unless (stringp uri)
      (office-reader-mcp--protocol-error -32602 "resources/read needs a uri"))
    (unless (string-match office-reader-mcp--uri-regexp uri)
      (office-reader-mcp--protocol-error -32002 (format "Resource not found: %s" uri)))
    (let* ((handle (match-string 1 uri)) (kind (match-string 2 uri)))
      (condition-case err
          (list :contents
                (vector
                 (if (equal kind "text")
                     (list :uri uri :mimeType "text/plain"
                           :text (plist-get (office-reader-mcp--op "get_text" (list :handle handle)) :text))
                   (list :uri uri :mimeType "application/json"
                         :text (office-reader-ops-encode-json
                                (office-reader-mcp--op "get_structure" (list :handle handle)))))))
        (office-reader-api-error
         (office-reader-mcp--protocol-error -32002 (format "Resource not found: %s (%s)" uri (cadr (cdr err)))))))))

;;;; Requests

(defun office-reader-mcp--initialize (params)
  "Handle initialize with PARAMS."
  (let* ((wanted (plist-get params :protocolVersion))
         (version (if (member wanted office-reader-mcp-protocol-versions)
                      wanted
                    (car office-reader-mcp-protocol-versions))))
    (list :protocolVersion version
          :capabilities (list :tools (list :listChanged :false)
                              :resources (list :subscribe :false :listChanged :false))
          :serverInfo (list :name "office-reader" :title "Office Reader" :version office-reader-version)
          :instructions office-reader-mcp--instructions)))

(defun office-reader-mcp--dispatch (method params)
  "The result of request METHOD with PARAMS, or signal a protocol error."
  (pcase method
    ("initialize" (office-reader-mcp--initialize params))
    ("ping" (make-hash-table :test 'equal))
    ("tools/list" (list :tools (office-reader-ops-list)))
    ("tools/call" (office-reader-mcp--call-tool params))
    ("resources/list" (office-reader-mcp--list-resources))
    ("resources/templates/list"
     (list :resourceTemplates
           (vector (list :uriTemplate "office-reader://document/{handle}/text" :name "Document text"
                         :mimeType "text/plain")
                   (list :uriTemplate "office-reader://document/{handle}/structure" :name "Document structure"
                         :mimeType "application/json"))))
    ("resources/read" (office-reader-mcp--read-resource params))
    (_ (office-reader-mcp--protocol-error -32601 (format "Method not found: %s" method)))))

(defun office-reader-mcp--handle-notification (method params)
  "Handle the notification METHOD with PARAMS."
  (pcase method
    ("notifications/cancelled"
     (when-let* ((id (plist-get params :requestId)))
       (puthash id t office-reader-mcp--cancelled)))
    (_ nil)))

(defun office-reader-mcp--handle-message (message)
  "Handle one decoded JSON-RPC MESSAGE; return the response plist, or nil for none."
  (cond
   ((not (and (office-reader-api--plist-p message) (equal (plist-get message :jsonrpc) "2.0")
              (stringp (plist-get message :method))))
    (if (and (office-reader-api--plist-p message) (plist-member message :id)
             (or (plist-member message :result) (plist-member message :error)))
        nil
      (office-reader-mcp--error (let ((raw (and (office-reader-api--plist-p message) (plist-get message :id))))
                                  (if (eq raw :null) nil raw))
                                -32600 "Invalid request")))
   ((not (plist-member message :id))
    (let ((params (plist-get message :params)))
      (office-reader-mcp--handle-notification (plist-get message :method)
                                              (if (eq params :null) nil params)))
    nil)
   (t
    (let* ((raw-id (plist-get message :id))
           (id (if (eq raw-id :null) nil raw-id))
           (raw-params (plist-get message :params))
           (params (if (eq raw-params :null) nil raw-params)))
      (if (gethash id office-reader-mcp--cancelled)
          (progn (remhash id office-reader-mcp--cancelled) nil)
        (condition-case err
            (office-reader-mcp--result id (office-reader-mcp--dispatch (plist-get message :method) params))
          (office-reader-mcp-protocol
           (office-reader-mcp--error id (cadr err) (nth 2 err)))
          (error
           (message "office-reader-mcp: %s" (error-message-string err))
           (office-reader-mcp--error id -32603 (error-message-string err)))))))))

(defun office-reader-mcp--handle-line (line)
  "Handle LINE, one JSON-RPC message or batch; write the response."
  (unless (string-blank-p line)
    (let ((parsed (condition-case nil
                      (json-parse-string line :object-type 'plist :array-type 'array
                                         :null-object :null :false-object :false)
                    (error 'parse-error))))
      (cond
       ((eq parsed 'parse-error)
        (office-reader-mcp--send (office-reader-mcp--error nil -32700 "Parse error")))
       ((vectorp parsed)
        (let ((responses (delq nil (mapcar #'office-reader-mcp--handle-message parsed))))
          (cond ((zerop (length parsed))
                 (office-reader-mcp--send (office-reader-mcp--error nil -32600 "Invalid request")))
                (responses (office-reader-mcp--send-response (vconcat responses))))))
       (t
        (when-let* ((response (office-reader-mcp--handle-message parsed)))
          (office-reader-mcp--send-response response)))))))

(defun office-reader-mcp--setup-io ()
  "Make stdin and stdout UTF-8."
  (set-keyboard-coding-system 'utf-8-unix)
  (set-terminal-coding-system 'utf-8-unix)
  (setq locale-coding-system 'utf-8-unix))

(defun office-reader-mcp-serve ()
  "Serve MCP on stdin and stdout until stdin closes."
  (office-reader-mcp--setup-io)
  (let ((inhibit-message nil) line)
    (while (setq line (condition-case nil (read-from-minibuffer "") (end-of-file nil)))
      (condition-case err
          (office-reader-mcp--handle-line line)
        (error (message "office-reader-mcp: %s" (error-message-string err)))))))

(provide 'office-reader-mcp)
;;; office-reader-mcp.el ends here
