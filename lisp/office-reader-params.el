;;; office-reader-params.el --- Engine parameter signatures as schemas  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Office Reader contributors

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The engine catalogs (`command-map/engines/*.json') describe each
;; command's parameters in a signature string such as
;;
;;   {"text": string, "raw"?: bool}
;;   {sample?: "budget"|"sales"}
;;   {path? | data: base64, name?}
;;   {index} | {all: true} → {rejected}
;;
;; `office-reader-params-parse' turns one into a schema plist:
;;
;;   (:fields (FIELD...)        in signature order
;;    :one-of ((NAME...)...)    groups of which at least one must be given
;;    :alternatives (SCHEMA...) for `{...} | {...}'; the first is the default
;;    :note STRING)             prose after the closing brace
;;
;; with FIELD = (:name STRING :required BOOL :type TYPE [:choices LIST]
;;               [:items number|string] [:nullable BOOL]) and TYPE one of
;; `string' `number' `int' `bool' `enum' `array' `json' `any'.
;;
;; `office-reader-params-ask' prompts for the fields of a schema in the
;; minibuffer and returns the parameter plist the engines take as JSON.

;;; Code:

(require 'cl-lib)
(require 'subr-x)

(defconst office-reader-params--head-regexp
  (rx bos (* space)
      (or (seq ?\" (group (+ (not ?\"))) ?\")
          (group (any alpha ?_ ?<) (* (any alnum ?_ ?< ?> ?.))))
      (? (group ?\?)) (* space)
      (group (or ?: eos ?\()))
  "Start of a field: its (quoted) name, an optional `?', then `:', `(' or the end.")

(defconst office-reader-params--int-words
  '("int" "integer" "n" "index" "count" "row" "col" "rows" "cols")
  "Type words naming whole numbers.")

(defconst office-reader-params--number-words
  '("number" "num" "float" "pt" "px" "deg" "ms" "percent" "size" "scale")
  "Type words naming numbers.")

(defconst office-reader-params--type-words
  '("bool" "boolean" "string" "number" "int" "integer" "null" "true" "false")
  "Words that name a type rather than a literal alternative.")

;;;; Scanning

(defun office-reader-params--skip-string (string i)
  "Index after the double-quoted run of STRING that starts at I."
  (let ((j (1+ i)) (n (length string)))
    (while (and (< j n) (not (eq (aref string j) ?\")))
      (setq j (+ j (if (eq (aref string j) ?\\) 2 1))))
    (min n (1+ j))))

(defun office-reader-params--close (string open)
  "Index of the `}' matching the `{' at index OPEN of STRING, or nil."
  (let ((i open) (depth 0) (n (length string)) found)
    (while (and (not found) (< i n))
      (pcase (aref string i)
        (?\" (setq i (1- (office-reader-params--skip-string string i))))
        (?{ (cl-incf depth))
        (?} (cl-decf depth)
            (when (zerop depth) (setq found i))))
      (cl-incf i))
    found))

(defun office-reader-params--split (string sep)
  "Split STRING at the top-level character SEP.
Quotes, brackets, braces and parentheses nest."
  (let ((i 0) (n (length string)) (depth 0) (start 0) parts)
    (while (< i n)
      (let ((c (aref string i)))
        (cond ((eq c ?\") (setq i (1- (office-reader-params--skip-string string i))))
              ((memq c '(?\[ ?{ ?\()) (cl-incf depth))
              ((memq c '(?\] ?} ?\))) (setq depth (max 0 (1- depth))))
              ((and (eq c sep) (zerop depth))
               (push (substring string start i) parts)
               (setq start (1+ i)))))
      (cl-incf i))
    (push (substring string start) parts)
    (nreverse parts)))

;;;; Types

(defun office-reader-params--alternatives (text)
  "The leading `a|b|\"c\"' alternatives of TEXT as a list of strings, or nil.
Alternatives that go on in another form (`\"a\" | {theme}', `\"a\"|\"b\"|…') are an
open set, not a choice, and give nil."
  (when (and (string-match
         (rx bos (* space)
             (group (or (seq ?\" (* (not ?\")) ?\") (+ (any alnum ?_ ?- ?.)))
                    (+ (* space) ?| (* space)
                       (or (seq ?\" (* (not ?\")) ?\") (+ (any alnum ?_ ?- ?.))))))
         text)
             (not (string-match-p (rx bos (* space) (or ?| ?… "...")) (substring text (match-end 0)))))
    (mapcar (lambda (alt) (string-trim (string-trim alt) "\"" "\""))
            (split-string (match-string 1 text) (rx (* space) ?| (* space))))))

(defun office-reader-params--word-type (word)
  "The scalar type named by WORD (a type word or an example literal)."
  (cond ((member word '("bool" "boolean" "true" "false")) 'bool)
        ((member word office-reader-params--int-words) 'int)
        ((member word office-reader-params--number-words) 'number)
        ((string-match-p (rx bos (? ?-) digit) word) 'number)
        (t 'string)))

(defun office-reader-params--array-type (text)
  "The type plist of an array TEXT (starting with `[')."
  (let* ((close (let ((depth 0) (i 0) found)
                  (while (and (not found) (< i (length text)))
                    (pcase (aref text i)
                      (?\[ (cl-incf depth))
                      (?\] (cl-decf depth) (when (zerop depth) (setq found i))))
                    (cl-incf i))
                  found))
         (inner (substring text 1 close))
         (names (mapcar #'string-trim (split-string inner "," t))))
    (if (and (cl-every (lambda (name) (string-match-p (rx bos (+ alpha) eos) name)) names)
             (not (string-match-p "|" inner)))
        (list :type 'array
              :items (if (and (null (cdr names))
                              (member (car names) '("word" "string" "name" "text" "path")))
                         'string
                       'number))
      (list :type 'json))))

(defun office-reader-params--classify (text)
  "The type plist for the type TEXT of a field."
  (let ((text (string-trim text)))
    (cond
     ((string-prefix-p "[" text) (office-reader-params--array-type text))
     ((string-prefix-p "{" text) (list :type 'json))
     ((office-reader-params--alternatives text)
      (let* ((alts (office-reader-params--alternatives text))
             (nullable (and (member "null" alts) t))
             (alts (remove "null" alts)))
        (cond
         ((and (cdr alts)
               (not (cl-intersection alts office-reader-params--type-words :test #'equal)))
          (list :type 'enum :choices alts :nullable nullable))
         ((cdr alts) (list :type 'json :nullable nullable))
         (t (append (office-reader-params--classify (car alts))
                    (list :nullable nullable))))))
     ((and (string-match-p "|" text) (string-match-p (rx bos (? ?\") (any alnum ?# ?_)) text))
      (list :type 'any))
     ((string-match (rx bos (? ?\") (group (+ (any alnum ?_ ?. ?-)))) text)
      (list :type (office-reader-params--word-type (match-string 1 text))))
     (t (list :type 'string)))))

;;;; Fields

(defun office-reader-params--field (part &optional in-group)
  "The field described by PART, or nil when PART is not a field.
IN-GROUP marks a member of a one-of group, which is never required alone."
  (when (string-match office-reader-params--head-regexp part)
    (let* ((name (or (match-string 1 part) (match-string 2 part)))
           (optional (match-string 3 part))
           (colon (equal (match-string 4 part) ":"))
           (type (if colon
                     (office-reader-params--classify (substring part (match-end 0)))
                   (list :type 'any))))
      (append (list :name name :required (not (or optional in-group)))
              type))))

(defun office-reader-params--bare-name-p (part)
  "Non-nil when PART is a field name without a type."
  (and (string-match office-reader-params--head-regexp part)
       (not (equal (match-string 4 part) ":"))))

(defun office-reader-params--members (segments)
  "Group the `|'-separated SEGMENTS of a part into one-of members.
A segment continues the previous member's type (`by?: rows|cols') when that
member has a type and the segment is a bare word."
  (let (members)
    (dolist (segment segments)
      (let ((previous (car members)))
        (if (and previous
                 (string-match-p ":" previous)
                 (not (string-match-p (rx (or ?\? ?:)) segment)))
            (setcar members (concat previous "|" segment))
          (push segment members))))
    (mapcar #'string-trim (nreverse members))))

(defun office-reader-params--shared-type-fields (members)
  "Fields for MEMBERS `\"a\"|\"b\"?: bool', all of the type the last one gives."
  (let* ((last-field (office-reader-params--field (car (last members))))
         (typed (cl-loop for m in (butlast members)
                         collect (string-trim m "\"" "\""))))
    (append (mapcar (lambda (name)
                      (append (list :name name :required (plist-get last-field :required))
                              (cl-subseq last-field 4)))
                    typed)
            (list last-field))))

(defun office-reader-params--note-groups (note fields)
  "One-of groups named by backticked names in NOTE that are in FIELDS."
  (when (and note
             (string-match (rx (group (+ (seq ?` (+ (any alnum ?_)) ?` (* (any ", ")) (? "or" (* space)))))
                               "is required")
                           note))
    (let ((names (mapcar (lambda (m) (string-trim m "`" "`"))
                         (seq-filter (lambda (s) (string-prefix-p "`" s))
                                     (split-string (match-string 1 note) (rx (any ", ")) t)))))
      (when (and (cdr names)
                 (cl-every (lambda (n) (cl-find n fields :key (lambda (f) (plist-get f :name))
                                                :test #'equal))
                           names))
        (list names)))))

;;;; Entry point

(defvar office-reader-params-parsers nil
  "Alist of format to the function that parses that engine's parameter signatures.
A format without an entry uses `office-reader-params-parse'; photocraft's
dialect (`\"x\":0..9=1') has its own in office-reader-photo-params.el.")

(defun office-reader-params-parse-for (format signature)
  "Parse SIGNATURE, a catalog parameter string of FORMAT's engine, into a schema plist."
  (funcall (or (alist-get format office-reader-params-parsers) #'office-reader-params-parse)
           signature))

(defun office-reader-params-parse (signature)
  "Parse the catalog parameter SIGNATURE string into a schema plist."
  (let* ((signature (string-trim (or signature "")))
         (close (and (string-prefix-p "{" signature)
                     (or (office-reader-params--close signature 0) (length signature)))))
    (if (not close)
        (list :fields nil :note (and (not (string-empty-p signature)) signature))
      (let* ((rest (string-trim (substring signature (min (length signature) (1+ close)))))
             (fields nil) (groups nil))
        (dolist (part (office-reader-params--split (substring signature 1 close) ?,))
          (let* ((part (string-trim part))
                 (segments (office-reader-params--split part ?|))
                 (members (office-reader-params--members segments)))
            (cond
             ((and (cdr segments) (string-prefix-p "\"" part)
                   (cl-every (lambda (s) (string-match office-reader-params--head-regexp s))
                             members)
                   (string-match-p ":" (car (last members))))
              (setq fields (append fields (office-reader-params--shared-type-fields members))))
             ((and (cdr members) (office-reader-params--bare-name-p (car members))
                   (cl-every (lambda (s) (string-match office-reader-params--head-regexp s))
                             members))
              (let ((fs (delq nil (mapcar (lambda (s) (office-reader-params--field s t)) members))))
                (setq fields (append fields fs))
                (when (cl-some (lambda (m) (and (string-match office-reader-params--head-regexp m)
                                                (not (match-string 3 m))))
                               members)
                  (push (mapcar (lambda (f) (plist-get f :name)) fs) groups))))
             (t (when-let* ((field (office-reader-params--field part)))
                  (setq fields (append fields (list field))))))))
        (setq groups (nreverse groups))
        (if (string-match (rx bos ?| (* space) ?{) rest)
            (let ((others (office-reader-params-parse (string-trim (substring rest 1)))))
              (list :alternatives (cons (list :fields fields :one-of groups)
                                        (or (plist-get others :alternatives) (list others)))
                    :note (plist-get others :note)))
          (list :fields fields
                :one-of (or groups (office-reader-params--note-groups rest fields))
                :note (and (not (string-empty-p rest)) rest)))))))

(defun office-reader-params-required-p (schema)
  "Non-nil when running a command with SCHEMA needs parameters from the user."
  (if-let* ((alternatives (plist-get schema :alternatives)))
      (cl-every #'office-reader-params-required-p alternatives)
    (or (plist-get schema :one-of)
        (cl-some (lambda (f) (plist-get f :required)) (plist-get schema :fields)))))

;;;; Missing parameters

(defconst office-reader-params--missing-regexp
  (rx "missing " (group (+ (seq ?` (+ (any alnum ?_)) ?`)
                           (* (any ", ")) (? "or" (* space)))))
  "Matches the engine's message naming the parameters a call lacked.")

(defconst office-reader-params--required-regexp
  (rx (group (+ (seq ?` (+ (any alnum ?_)) ?`) (* (any ", ")) (? "or" (* space))))
      (* (not (any ?`))) "is required")
  "Matches the engine's message `\\=`a\\=` or \\=`b\\=` (type) is required'.")

(defun office-reader-params--missing-names (message)
  "The parameter names the engine's error MESSAGE says are missing or required."
  (when (or (string-match office-reader-params--missing-regexp message)
            (string-match office-reader-params--required-regexp message))
    (mapcar (lambda (m) (string-trim m "`" "`"))
            (seq-filter (lambda (s) (string-prefix-p "`" s))
                        (split-string (match-string 1 message) (rx (any ", ")) t)))))

(defun office-reader-params-require-missing (schema message)
  "SCHEMA with the parameters the engine's error MESSAGE says are missing required.
One missing parameter becomes a required field (added as an untyped one when
SCHEMA does not list it); several become a one-of group.  Nil when MESSAGE names
none."
  (when-let* ((names (office-reader-params--missing-names message)))
    (let ((schema (copy-sequence schema)))
      (dolist (name names)
        (unless (cl-find name (plist-get schema :fields)
                         :key (lambda (f) (plist-get f :name)) :test #'equal)
          (setq schema (plist-put schema :fields
                                  (append (plist-get schema :fields)
                                          (list (list :name name :required nil :type 'any)))))))
      (if (cdr names)
          (plist-put schema :one-of (list names))
        (plist-put schema :fields
                   (mapcar (lambda (f)
                             (if (equal (plist-get f :name) (car names))
                                 (plist-put (copy-sequence f) :required t)
                               f))
                           (plist-get schema :fields)))))))

;;;; Asking

(defvar office-reader-params-field-reader nil
  "Function (FIELD DEFAULT) returning the value of FIELD, or nil to prompt.
Bound by callers that fill parameters without a person at the minibuffer;
the value is what the engine takes (a string, number, `t', `:false', a vector
or a plist).")

(defun office-reader-params-key (name)
  "The plist key for the parameter NAME."
  (intern (concat ":" name)))

(defun office-reader-params--parse-json (text)
  "Parse TEXT as JSON into plists and vectors, signalling a `user-error'."
  (condition-case nil
      (json-parse-string text :object-type 'plist :array-type 'array
                         :null-object :null :false-object :false)
    (error (user-error "Not valid JSON: %s" text))))

(defun office-reader-params-coerce (field text)
  "The value of FIELD for the user's input TEXT."
  (let ((text (string-trim text)))
    (if (and (string-empty-p text) (plist-get field :nullable))
        :null
      (pcase (plist-get field :type)
        ('bool (if (member (downcase text) '("true" "yes" "t" "on" "1")) t :false))
        ((or 'number 'int)
         (unless (string-match-p (rx bos (? ?-) (+ digit) (? ?. (+ digit)) eos) text)
           (user-error "%s must be a number" (plist-get field :name)))
         (let ((n (string-to-number text)))
           (if (eq (plist-get field :type) 'int) (round n) n)))
        ('array
         (vconcat (mapcar (lambda (item)
                            (if (eq (plist-get field :items) 'string)
                                item
                              (office-reader-params-coerce '(:type number) item)))
                          (split-string text "[, ]+" t))))
        ('json (office-reader-params--parse-json text))
        ('any (condition-case nil
                  (office-reader-params--parse-json text)
                (user-error text)))
        (_ text)))))

(defun office-reader-params--prompt (field)
  "The minibuffer prompt for FIELD."
  (format "%s%s: " (plist-get field :name)
          (pcase (plist-get field :type)
            ('array " (comma separated)")
            ('json " (JSON)")
            (_ ""))))

(defun office-reader-params-read-field (field &optional default)
  "Ask for the value of FIELD in the minibuffer; DEFAULT is the initial one."
  (or (and office-reader-params-field-reader
           (funcall office-reader-params-field-reader field default))
      (let ((prompt (office-reader-params--prompt field))
            (initial (and default (not (eq default :null))
                          (if (stringp default) default (json-serialize default)))))
        (pcase (plist-get field :type)
          ('bool (office-reader-params-coerce
                  field (completing-read prompt '("true" "false") nil t
                                         (and (eq default t) "true"))))
          ('enum (completing-read prompt (plist-get field :choices) nil t initial))
          ((or 'number 'int)
           (office-reader-params-coerce field (read-string prompt initial)))
          (_ (office-reader-params-coerce field (read-string prompt initial)))))))

(defun office-reader-params--field-named (schema name)
  "The field of SCHEMA called NAME."
  (cl-find name (plist-get schema :fields)
           :key (lambda (f) (plist-get f :name)) :test #'equal))

(defun office-reader-params--alternative-label (schema)
  "A short label naming the fields of the alternative SCHEMA."
  (mapconcat (lambda (f) (plist-get f :name)) (plist-get schema :fields) " + "))

(defun office-reader-params-ask (schema &optional defaults)
  "Ask for the parameters SCHEMA requires and return them as a plist.
DEFAULTS is a plist of values already known; they are offered as initial input
and not asked again when SCHEMA does not require them."
  (if-let* ((alternatives (plist-get schema :alternatives)))
      (let* ((labels (mapcar (lambda (a) (cons (office-reader-params--alternative-label a) a))
                             alternatives))
             (choice (completing-read "Parameters: " (mapcar #'car labels) nil t)))
        (office-reader-params-ask (cdr (assoc choice labels)) defaults))
    (let ((params nil))
      (dolist (field (plist-get schema :fields))
        (let ((key (office-reader-params-key (plist-get field :name))))
          (when (and (plist-get field :required)
                     (not (plist-member params key)))
            (setq params (plist-put params key
                                    (office-reader-params-read-field
                                     field (plist-get defaults key)))))))
      (dolist (group (plist-get schema :one-of))
        (unless (cl-some (lambda (name)
                           (let ((key (office-reader-params-key name)))
                             (or (plist-member params key) (plist-member defaults key))))
                         group)
          (let* ((name (if (cdr group)
                           (completing-read (format "Give one of (%s): " (string-join group ", "))
                                            group nil t)
                         (car group)))
                 (field (office-reader-params--field-named schema name)))
            (setq params (plist-put params (office-reader-params-key name)
                                    (office-reader-params-read-field
                                     field (plist-get defaults (office-reader-params-key name))))))))
      params)))

(provide 'office-reader-params)
;;; office-reader-params.el ends here
