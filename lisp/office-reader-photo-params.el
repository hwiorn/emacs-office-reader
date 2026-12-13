;;; office-reader-photo-params.el --- photocraft parameter signatures as schemas  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; photocraft describes a command's parameters as
;;
;;   {"inBlack":0..253=0,"gamma":0.01..9.99=1,"red":json,"mode":"a|b"="a"?}
;;
;; where `=VALUE' is the default, a trailing `?' marks an optional field,
;; `A..B' is a range, `"a|b"' a choice and parentheses carry prose.
;; `office-reader-photo-params-parse' turns such a signature into the schema
;; plist `office-reader-params' defines (plus `:default' and `:range' on a
;; field), so the generic prompts and forms work for photo commands.
;; `office-reader-photo-params-form-schema' keeps the fields a form can ask
;; for, and `office-reader-photo-params-defaults' seeds it.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'office-reader-params)

(defconst office-reader-photo-params--int-words
  '("i8" "i16" "i32" "i64" "u8" "u16" "u32" "u64" "usize" "uint" "int" "px" "index" "n")
  "Type words naming whole numbers.")

(defconst office-reader-photo-params--number-words
  '("number" "f32" "f64" "float" "deg" "ppi" "pt" "percent" "ms")
  "Type words naming numbers.")

(defconst office-reader-photo-params--string-words
  '("str" "string" "text" "name" "path" "color")
  "Type words naming strings.")

;;; Scanning

(defun office-reader-photo-params--scan (string start stop-at)
  "Index in STRING of the first top-level character in STOP-AT at or after START.
Quoted strings and brackets nest, and so does prose in parentheses, inside which
quotes and braces mean nothing (\"(the dialog's list: {a)\" is one comment).  A
`}' that closes more than was opened also stops the scan; nil when nothing does."
  (let ((i start) (n (length string)) (parens 0) (depth 0) found)
    (while (and (< i n) (not found))
      (let ((c (aref string i)))
        (cond
         ((> parens 0)
          (cond ((eq c ?\() (cl-incf parens)) ((eq c ?\)) (cl-decf parens))))
         ((eq c ?\") (setq i (1- (office-reader-params--skip-string string i))))
         ((eq c ?\() (cl-incf parens))
         ((and (memq c stop-at) (zerop depth)) (setq found i))
         ((memq c '(?\[ ?{)) (cl-incf depth))
         ((memq c '(?\] ?})) (if (zerop depth) (setq found i) (cl-decf depth)))))
      (cl-incf i))
    found))

(defun office-reader-photo-params--close (signature)
  "Index of the `}' closing the `{' that starts SIGNATURE, or nil."
  (let ((i (office-reader-photo-params--scan signature 1 '(?})))) 
    (and i (eq (aref signature i) ?}) i)))

(defun office-reader-photo-params--split (body)
  "The comma-separated top-level parts of BODY."
  (let ((start 0) parts at)
    (while (setq at (office-reader-photo-params--scan body start '(?,)))
      (push (substring body start at) parts)
      (setq start (1+ at)))
    (nreverse (cons (substring body start) parts))))

(defun office-reader-photo-params--strip-comment (text)
  "TEXT without the parenthesised prose that follows the type."
  (let ((text (string-trim text)))
    (while (and (string-suffix-p ")" text)
                (let ((depth 0) (i (1- (length text))) start)
                  (while (and (>= i 0) (not start))
                    (pcase (aref text i)
                      (?\) (cl-incf depth))
                      (?\( (cl-decf depth) (when (zerop depth) (setq start i))))
                    (cl-decf i))
                  (when start
                    (setq text (string-trim (substring text 0 start)))
                    t))))
    text))

(defun office-reader-photo-params--split-default (text)
  "Split TEXT at its top-level `=' into (TYPE . DEFAULT), DEFAULT nil when none."
  (let ((depth 0) (i 0) (n (length text)) (quoted nil) at)
    (while (and (< i n) (not at))
      (let ((c (aref text i)))
        (cond (quoted (when (eq c ?\") (setq quoted nil)))
              ((eq c ?\") (setq quoted t))
              ((memq c '(?\( ?\[ ?\{)) (cl-incf depth))
              ((memq c '(?\) ?\] ?\})) (cl-decf depth))
              ((and (eq c ?=) (zerop depth)) (setq at i))))
      (cl-incf i))
    (if at
        (cons (string-trim (substring text 0 at)) (string-trim (substring text (1+ at))))
      (cons text nil))))

(defun office-reader-photo-params--default-value (type default)
  "DEFAULT, the text after `=', as the value of a field of TYPE (a plist)."
  (let ((default (string-trim (string-trim default) "\"" "\"")))
    (pcase (plist-get type :type)
      ('bool (member default '("true")))
      ((or 'int 'number)
       (and (string-match-p (rx bos (? ?-) (+ digit) (? ?. (+ digit)) eos) default)
            (string-to-number default)))
      (_ default))))

(defun office-reader-photo-params--type (text)
  "The type plist for the type TEXT of a field."
  (let ((text (string-trim text)))
    (cond
     ((string-empty-p text) (list :type 'any))
     ((string-match (rx bos (group (? ?-) (+ digit) (? ?. (+ digit))) ".." (group (? ?-) (+ digit) (? ?. (+ digit))))
                    text)
      (let ((lo (match-string 1 text)) (hi (match-string 2 text)))
        (list :type (if (or (string-search "." lo) (string-search "." hi)) 'number 'int)
              :range (cons (string-to-number lo) (string-to-number hi)))))
     ((string-match-p (rx bos (? ?-) (+ digit) (? ?. (+ digit)) eos) text)
      (list :type 'number))
     ((string= text "bool") (list :type 'bool))
     ((string-match (rx bos ?\" (group (+ (not ?\"))) ?\" eos) text)
      (let ((inner (match-string 1 text)))
        (if (and (string-search "|" inner) (not (string-prefix-p "#" inner)))
            (list :type 'enum :choices (split-string inner "|" t))
          (list :type 'string))))
     ((string-prefix-p "[" text)
      (cond ((string-match-p (rx bos "[[") text) (list :type 'json))
            ((string-match-p (rx bos "[" (or "i32" "u32" "u64" "uint" "px" "number" "f32" "f64" "id" "n") (any "],")) text)
             (list :type 'array :items 'number))
            ((string-match-p (rx bos "[" (or "str" "text" "name" "string") (any "],")) text)
             (list :type 'array :items 'string))
            (t (list :type 'json))))
     ((string-prefix-p "{" text) (list :type 'json))
     ((member text office-reader-photo-params--int-words) (list :type 'int))
     ((member text office-reader-photo-params--number-words) (list :type 'number))
     ((member text office-reader-photo-params--string-words) (list :type 'string))
     ((string= text "json") (list :type 'json))
     (t (list :type 'any)))))

(defun office-reader-photo-params--field (part)
  "The field PART (`\"name\"?: type=default (prose)') describes, or nil."
  (when (string-match (rx bos (* space) ?\" (group (+ (not ?\"))) ?\" (group (? ?\?)) (* space) ?:
                          (group (* anything)))
                      part)
    (let* ((name (match-string 1 part))
           (name-optional (not (string-empty-p (match-string 2 part))))
           (body (office-reader-photo-params--strip-comment (match-string 3 part)))
           (type-optional (string-suffix-p "?" body))
           (body (if type-optional (string-trim-right (substring body 0 -1)) body))
           (split (office-reader-photo-params--split-default body))
           (type (office-reader-photo-params--type (car split)))
           (default (and (cdr split) (office-reader-photo-params--default-value type (cdr split)))))
      ;; Free JSON (`"red":json') is documented in the prose, not marked optional: ask only
      ;; when the engine says it is missing.
      (append (list :name name
                    :required (not (or name-optional type-optional (cdr split)
                                       (eq (plist-get type :type) 'json))))
              type
              (and default (list :default default))))))

(defun office-reader-photo-params-parse (signature)
  "Parse the photocraft parameter SIGNATURE string into a schema plist."
  (let* ((signature (string-trim (or signature "")))
         (close (and (string-prefix-p "{" signature)
                     (office-reader-photo-params--close signature))))
    (if (not close)
        (list :fields nil :note (and (not (string-empty-p signature)) signature))
      (list :fields (delq nil (mapcar (lambda (part)
                                        (office-reader-photo-params--field (string-trim part)))
                                      (office-reader-photo-params--split (substring signature 1 close))))
            :note (let ((rest (string-trim (substring signature (1+ close)))))
                    (and (not (string-empty-p rest)) rest))))))

(defun office-reader-photo-params-form-schema (schema)
  "SCHEMA reduced to the fields a form asks for: scalars, choices and number lists.
Nested objects, ids and free JSON stay out unless they are required."
  (list :fields (cl-remove-if-not
                 (lambda (field)
                   (or (plist-get field :required)
                       (memq (plist-get field :type) '(int number bool enum string array))))
                 (plist-get schema :fields))
        :one-of nil :note (plist-get schema :note)))

(defun office-reader-photo-params-defaults (schema)
  "The plist of every field's default in SCHEMA."
  (let (defaults)
    (dolist (field (plist-get schema :fields) defaults)
      (when (plist-member field :default)
        (setq defaults (plist-put defaults (office-reader-params-key (plist-get field :name))
                                  (plist-get field :default)))))))

(setf (alist-get 'photo office-reader-params-parsers) #'office-reader-photo-params-parse)

(provide 'office-reader-photo-params)
;;; office-reader-photo-params.el ends here
