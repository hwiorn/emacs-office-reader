;;; office-reader-params-test.el --- Parameter signature parser tests  -*- lexical-binding: t; -*-

;;; Commentary:

;; The parser must accept every "params" signature of the three engine
;; catalogs and turn the common shapes into the documented schema.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'office-reader-params)
(require 'office-reader-command-map)

(defun office-reader-params-test--field (schema name)
  "The field called NAME in SCHEMA."
  (cl-find name (plist-get schema :fields) :key (lambda (f) (plist-get f :name))
           :test #'equal))

(ert-deftest office-reader-params-test-empty-object ()
  (let ((schema (office-reader-params-parse "{}")))
    (should-not (plist-get schema :fields))
    (should-not (office-reader-params-required-p schema))))

(ert-deftest office-reader-params-test-required-and-optional ()
  (let* ((schema (office-reader-params-parse "{\"text\": string, \"raw\"?: bool}"))
         (text (office-reader-params-test--field schema "text"))
         (raw (office-reader-params-test--field schema "raw")))
    (should (plist-get text :required))
    (should (eq (plist-get text :type) 'string))
    (should-not (plist-get raw :required))
    (should (eq (plist-get raw :type) 'bool))
    (should (office-reader-params-required-p schema))))

(ert-deftest office-reader-params-test-enum-alternatives ()
  (let* ((schema (office-reader-params-parse "{sample?: \"budget\"|\"sales\"|\"grades\"}"))
         (sample (office-reader-params-test--field schema "sample")))
    (should (eq (plist-get sample :type) 'enum))
    (should (equal (plist-get sample :choices) '("budget" "sales" "grades")))
    (should-not (plist-get sample :required))))

(ert-deftest office-reader-params-test-bare-enum-with-description ()
  (let* ((schema (office-reader-params-parse
                  "{mode?: cycle|sentence|lower|upper} — cycle is the default"))
         (mode (office-reader-params-test--field schema "mode")))
    (should (equal (plist-get mode :choices) '("cycle" "sentence" "lower" "upper")))
    (should (string-match-p "default" (plist-get schema :note)))))

(ert-deftest office-reader-params-test-numbers-and-arrays ()
  (let ((schema (office-reader-params-parse
                 "{size?: [w,h] pt, w?: pt, n: index, ids?: [index], pair?: [from, to]}")))
    (should (eq (plist-get (office-reader-params-test--field schema "size") :type) 'array))
    (should (eq (plist-get (office-reader-params-test--field schema "size") :items) 'number))
    (should (eq (plist-get (office-reader-params-test--field schema "w") :type) 'number))
    (should (eq (plist-get (office-reader-params-test--field schema "n") :type) 'int))
    (should (eq (plist-get (office-reader-params-test--field schema "ids") :type) 'array))))

(ert-deftest office-reader-params-test-one-of-group ()
  (let ((schema (office-reader-params-parse "{path? | data: base64, name?}")))
    (should (equal (plist-get schema :one-of) '(("path" "data"))))
    (should (office-reader-params-required-p schema))
    (should-not (plist-get (office-reader-params-test--field schema "path") :required))))

(ert-deftest office-reader-params-test-all-optional-alternatives-need-nothing ()
  (let ((schema (office-reader-params-parse "{rows? | cols? | by?: rows|cols}")))
    (should-not (plist-get schema :one-of))
    (should-not (office-reader-params-required-p schema))
    (should (equal (plist-get (office-reader-params-test--field schema "by") :choices)
                   '("rows" "cols")))))

(ert-deftest office-reader-params-test-shared-type-over-quoted-names ()
  (let ((schema (office-reader-params-parse "{\"moves\"|\"comments\"?: bool (all)}")))
    (should (equal (mapcar (lambda (f) (plist-get f :type)) (plist-get schema :fields))
                   '(bool bool)))))

(ert-deftest office-reader-params-test-unclosed-signature-keeps-its-fields ()
  (let ((schema (office-reader-params-parse "{\"path\": string, \"copies\"?: 1-999")))
    (should (equal (mapcar (lambda (f) (plist-get f :name)) (plist-get schema :fields))
                   '("path" "copies")))))

(ert-deftest office-reader-params-test-one-of-from-note ()
  (let ((schema (office-reader-params-parse
                 "{\"name\"?: string, \"eastAsia\"?: string} (`name` or `eastAsia` is required)")))
    (should (equal (plist-get schema :one-of) '(("name" "eastAsia"))))))

(ert-deftest office-reader-params-test-alternative-objects ()
  (let ((schema (office-reader-params-parse "{index} | {all: true} → {rejected}")))
    (should (= 2 (length (plist-get schema :alternatives))))
    (should (office-reader-params-test--field
             (car (plist-get schema :alternatives)) "index"))
    (should (eq (plist-get (office-reader-params-test--field
                            (cadr (plist-get schema :alternatives)) "all")
                           :type)
                'bool))))

(ert-deftest office-reader-params-test-nested-object-is-json ()
  (let* ((schema (office-reader-params-parse
                  "{range?, keys: [{column: \"B\", order: asc|desc}], matchCase?}"))
         (keys (office-reader-params-test--field schema "keys")))
    (should (eq (plist-get keys :type) 'json))
    (should (plist-get keys :required))
    (should (office-reader-params-test--field schema "matchCase"))))

(ert-deftest office-reader-params-test-untyped-field-is-any ()
  (let ((schema (office-reader-params-parse "{range?, id}")))
    (should (eq (plist-get (office-reader-params-test--field schema "id") :type) 'any))))

(ert-deftest office-reader-params-test-open-alternatives-are-not-a-choice ()
  (let ((schema (office-reader-params-parse
                 "{color: \"#C00000\" | \"auto\" | {theme: 4}, name: \"Good\"|\"Bad\"|…}")))
    (should (eq (plist-get (office-reader-params-test--field schema "color") :type) 'any))
    (should (eq (plist-get (office-reader-params-test--field schema "name") :type) 'any))))

(ert-deftest office-reader-params-test-nullable-union ()
  (let ((schema (office-reader-params-parse "{\"color\": \"RRGGBB\" | null}")))
    (should (eq (plist-get (office-reader-params-test--field schema "color") :type) 'string))
    (should (plist-get (office-reader-params-test--field schema "color") :nullable))))

(ert-deftest office-reader-params-test-commas-inside-brackets-do-not-split ()
  (let ((schema (office-reader-params-parse
                 "{points: [[x, y], …] slide pt (≥ 2), closed?: bool}")))
    (should (equal (mapcar (lambda (f) (plist-get f :name)) (plist-get schema :fields))
                   '("points" "closed")))))

(ert-deftest office-reader-params-test-every-catalog-signature-parses ()
  (let ((counts nil))
    (dolist (format '(grid deck word))
      (let ((n 0))
        (dolist (cmd (office-reader-command-map--engine-commands
                      (office-reader-command-map--read-engine format)))
          (let* ((signature (alist-get 'params cmd))
                 (schema (office-reader-params-parse signature)))
            (should (listp schema))
            (dolist (field (plist-get schema :fields))
              (should (stringp (plist-get field :name)))
              (should (memq (plist-get field :type)
                            '(string number int bool enum array json any))))
            (cl-incf n)))
        (push (cons format n) counts)))
    (should (equal (sort (copy-sequence counts) (lambda (a b) (string< (car a) (car b))))
                   '((deck . 332) (grid . 393) (word . 685))))))

(ert-deftest office-reader-params-test-missing-parameters-become-required ()
  (let* ((schema (office-reader-params-parse "{tool: enum1|enum2, output?}"))
         (one (office-reader-params-require-missing
               schema "invalid parameters for `x`: missing `range` (the input range)"))
         (several (office-reader-params-require-missing
                   (office-reader-params-parse "{range?, categories?, removeSeries?}")
                   "missing `range`, `categories` or `removeSeries`")))
    (should (plist-get (office-reader-params-test--field one "range") :required))
    (should (eq (plist-get (office-reader-params-test--field one "range") :type) 'any))
    (should (equal (plist-get several :one-of) '(("range" "categories" "removeSeries"))))
    (should-not (office-reader-params-require-missing schema "no such object"))))

(defmacro office-reader-params-test--with-answers (answers &rest body)
  "Run BODY with the minibuffer readers answering from ANSWERS in order."
  (declare (indent 1))
  `(let ((answers ,answers) (asked nil))
     (cl-letf (((symbol-function 'read-string)
                (lambda (prompt &rest _) (push prompt asked) (pop answers)))
               ((symbol-function 'completing-read)
                (lambda (prompt &rest _) (push prompt asked) (pop answers))))
       (list (progn ,@body) (nreverse asked)))))

(ert-deftest office-reader-params-test-ask-reads-only-required-fields ()
  (pcase-let ((`(,params ,asked)
               (office-reader-params-test--with-answers '("hello" "true")
                 (office-reader-params-ask
                  (office-reader-params-parse "{\"text\": string, \"raw\"?: bool, flag: bool}")))))
    (should (equal params '(:text "hello" :flag t)))
    (should (equal asked '("text: " "flag: ")))))

(ert-deftest office-reader-params-test-ask-coerces-by-type ()
  (pcase-let ((`(,params ,_)
               (office-reader-params-test--with-answers '("12" "1.5" "a, b" "{\"x\": 1}" "A1:B2" "off")
                 (office-reader-params-ask
                  (office-reader-params-parse
                   "{n: index, f: pt, names: [word], obj: {x}, ref, on: bool}")))))
    (should (equal (plist-get params :n) 12))
    (should (equal (plist-get params :f) 1.5))
    (should (equal (plist-get params :names) ["a" "b"]))
    (should (equal (plist-get params :obj) '(:x 1)))
    (should (equal (plist-get params :ref) "A1:B2"))
    (should (eq (plist-get params :on) :false))))

(ert-deftest office-reader-params-test-ask-rejects-a-non-number ()
  (should-error (office-reader-params-test--with-answers '("abc")
                  (office-reader-params-ask (office-reader-params-parse "{n: pt}")))
                :type 'user-error))

(ert-deftest office-reader-params-test-ask-which-of-a-one-of-group ()
  (pcase-let ((`(,params ,asked)
               (office-reader-params-test--with-answers '("data" "QUJD")
                 (office-reader-params-ask
                  (office-reader-params-parse "{path? | data: base64}")))))
    (should (equal params '(:data "QUJD")))
    (should (string-match-p "path, data" (car asked)))))

(ert-deftest office-reader-params-test-ask-one-of-satisfied-by-defaults ()
  (pcase-let ((`(,params ,asked)
               (office-reader-params-test--with-answers nil
                 (office-reader-params-ask
                  (office-reader-params-parse "{path? | data: base64}") '(:path "/x")))))
    (should-not params)
    (should-not asked)))

(ert-deftest office-reader-params-test-ask-which-alternative ()
  (pcase-let ((`(,params ,_)
               (office-reader-params-test--with-answers '("all" "true")
                 (office-reader-params-ask (office-reader-params-parse "{index} | {all: true}")))))
    (should (equal params '(:all t)))))

(ert-deftest office-reader-params-test-field-reader-hook-replaces-prompting ()
  (let ((office-reader-params-field-reader (lambda (field _default) (plist-get field :name))))
    (should (equal (office-reader-params-ask (office-reader-params-parse "{a: string, b: string}"))
                   '(:a "a" :b "b")))))

(provide 'office-reader-params-test)
;;; office-reader-params-test.el ends here
