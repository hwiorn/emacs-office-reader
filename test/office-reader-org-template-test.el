;;; office-reader-org-template-test.el --- Tests of Org to office templates  -*- lexical-binding: t; -*-

;; Placeholder language, Org sources, validation and file names run without
;; modules; the per-format tests (word, deck, grid, hwp) load their module or
;; skip unless OFFICE_READER_REQUIRE_MODULES lists it.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'org)
(require 'office-reader)
(require 'office-reader-org-template)
(require 'office-reader-org-template-util)

;;;; Template language

(ert-deftest ort-tokens-and-escapes ()
  (let ((tree (office-reader-org-template--parse "A {{name}} \\{{lit}} {{!note}}B")))
    (should (equal (mapcar #'car tree) '(text var text escape text comment text)))
    (should (equal (nth 1 (nth 1 tree)) "{{name}}"))))

(ert-deftest ort-parse-sections ()
  (let* ((tree (office-reader-org-template--parse
                "{{#items}}[{{title}}]{{/items}}{{#if a}}Y{{else}}N{{/if}}{{#unless b}}U{{/unless}}"))
         (section (car tree)) (cond-node (cadr tree)) (unless-node (nth 2 tree)))
    (should (eq (car section) 'section))
    (should (equal (nth 2 section) "items"))
    (should (eq (car (car (nth 3 section))) 'text))
    (should (eq (car cond-node) 'if))
    (should-not (nth 3 cond-node))
    (should (equal (mapcar #'car (nth 4 cond-node)) '(text)))
    (should (equal (mapcar #'car (nth 5 cond-node)) '(text)))
    (should (nth 3 unless-node))))

(ert-deftest ort-parse-errors ()
  (dolist (bad '("{{#a}}x" "x{{/a}}" "{{#a}}{{/b}}" "{{#if a}}x" "{{else}}" "{{}}" "{{a b}}"
                 "{{#if}}x{{/if}}"))
    (let ((err (should-error (office-reader-org-template--parse bad)
                             :type 'office-reader-org-template-error)))
      (should (string-match-p "{{" (error-message-string err))))))

(ert-deftest ort-render-string-scalars-and-sections ()
  (let* ((ctx (ort-test--context "#+TITLE: Hi
#+VAR: who World
#+NAME: items
| name | qty |
|------+-----|
| Ann  | 2   |
| Bo   | 0   |
"))
         (scope (office-reader-org-template--global-scope ctx)))
    (should (equal (office-reader-org-template--render-string "{{title}} {{who}}" scope ctx)
                   "Hi World"))
    (should (equal (office-reader-org-template--render-string
                    "{{#items}}{{@index}}/{{@count}} {{name}}={{qty}};{{/items}}" scope ctx)
                   "1/2 Ann=2;2/2 Bo=0;"))
    (should (equal (office-reader-org-template--render-string
                    "{{#items}}{{#if qty}}{{name}}{{else}}-{{/if}} {{/items}}" scope ctx)
                   "Ann - "))
    (should (equal (office-reader-org-template--render-string
                    "{{#unless nothing}}none{{/unless}}\\{{x}}" scope ctx 'empty)
                   "none{{x}}"))))

(ert-deftest ort-missing-policies ()
  (let* ((ctx (ort-test--context "#+TITLE: T\n"))
         (scope (office-reader-org-template--global-scope ctx)))
    (let ((err (should-error (office-reader-org-template--render-string "a {{nope}}" scope ctx)
                             :type 'office-reader-org-template-error)))
      (should (string-match-p "{{nope}}" (error-message-string err))))
    (should (equal (office-reader-org-template--render-string "a {{nope}}" scope ctx 'leave)
                   "a {{nope}}"))
    (should (equal (office-reader-org-template--render-string "a {{nope}}!" scope ctx 'empty)
                   "a !"))))

;;;; Org sources

(ert-deftest ort-keywords-vars-and-properties ()
  (let ((ctx (ort-test--context ":PROPERTIES:
:Client_Name: Acme
:END:
#+TITLE: Report
#+AUTHOR: Ada
#+DATE: <2026-12-12 Sat>
#+VAR: city Seoul
#+VAR: motto = \"Hello  there\"
#+PROPERTY: region EMEA
")))
    (cl-flet ((v (name) (office-reader-org-template--lookup
                         (office-reader-org-template--global-scope ctx) name)))
      (should (equal (v "title") "Report"))
      (should (equal (v "author") "Ada"))
      (should (equal (v "date") "2026-12-12"))
      (should (equal (v "city") "Seoul"))
      (should (equal (v "motto") "Hello  there"))
      (should (equal (v "region") "EMEA"))
      (should (equal (v "client_name") "Acme"))
      (should (string-match-p "\\`[0-9]\\{4\\}-" (v "today")))
      (should-not (v "missing")))))

(ert-deftest ort-named-table-list-and-results ()
  (let ((ctx (ort-test--context "#+NAME: t1
| Item name | Price |
|-----------+-------|
| Pen       | 1.5   |
| [[https://x.org][Ink]] | 3 |

#+NAME: l1
- one
- two
- term :: description

#+NAME: note
: first
: second

#+RESULTS: calc
: 42

#+NAME: bare
| a | b |
| 1 | 2 |
")))
    (cl-flet ((v (name) (office-reader-org-template--lookup
                         (office-reader-org-template--global-scope ctx) name)))
      (should (equal (v "t1") '(:records ((("item_name" . "Pen") ("price" . "1.5"))
                                           (("item_name" . "Ink") ("price" . "3"))))))
      (should (equal (mapcar (lambda (r) (alist-get "item" r nil nil #'equal))
                             (cadr (v "l1")))
                     '("one" "two" "description")))
      (should (equal (alist-get "term" (nth 2 (cadr (v "l1"))) nil nil #'equal) "term"))
      (should (equal (v "note") "first\nsecond"))
      (should (equal (v "calc") "42"))
      (should (equal (alist-get "col1" (car (cadr (v "bare"))) nil nil #'equal) "a")))))

(ert-deftest ort-template-field-subtrees ()
  (let* ((ctx (ort-test--context "* Summary
:PROPERTIES:
:TEMPLATE_FIELD: summary
:Owner: Ann
:END:
Some *bold* body.
** Child one
Body one
** Child two
:PROPERTIES:
:Owner: Bo
:END:
Body two
"))
         (scope (office-reader-org-template--global-scope ctx)))
    (should (equal (office-reader-org-template--render-string "{{summary.title}}/{{summary.owner}}" scope ctx)
                   "Summary/Ann"))
    (should (equal (office-reader-org-template--render-string
                    "{{#summary.children}}{{title}}:{{owner}}:{{body}};{{/summary.children}}" scope ctx)
                   "Child one::Body one;Child two:Bo:Body two;"))
    (let ((record (cadr (office-reader-org-template--lookup scope "summary"))))
      (should (equal (cadr (alist-get "body" record nil nil #'equal))
                     "Some *bold* body.\n")))))

(ert-deftest ort-jobs-and-merge-settings ()
  (let* ((ctx (ort-test--context "#+TEMPLATE: a.docx
#+TEMPLATE_OUTPUT: out/a.pdf
#+TEMPLATE: b.pptx
#+MERGE_SOURCE: clients
#+MERGE_OUTPUT: out/{{name}}.docx
#+MERGE_COMBINE: yes
#+TEMPLATE_MISSING: leave
#+TEMPLATE_BABEL: t
"))
         (jobs (office-reader-org-template-ctx-jobs ctx)))
    (should (equal (mapcar (lambda (j) (plist-get j :template)) jobs) '("a.docx" "b.pptx")))
    (should (equal (plist-get (car jobs) :output) "out/a.pdf"))
    (should-not (plist-get (cadr jobs) :output))
    (should (equal (office-reader-org-template-ctx-merge ctx)
                   '(:source "clients" :output "out/{{name}}.docx" :combine t)))
    (should (eq (plist-get (office-reader-org-template-ctx-options ctx) :missing) 'leave))
    (should (plist-get (office-reader-org-template-ctx-options ctx) :babel))))

(ert-deftest ort-default-output-names ()
  (should (equal (office-reader-org-template--default-output "/d/report.org" "x/t.dotx") "/d/report.docx"))
  (should (equal (office-reader-org-template--default-output "/d/report.org" "t.potx") "/d/report.pptx"))
  (should (equal (office-reader-org-template--default-output "/d/report.org" "t.ott") "/d/report.odt"))
  (should (equal (office-reader-org-template--default-output "/d/report.org" "t.xltx") "/d/report.xlsx"))
  (should (equal (office-reader-org-template--default-output "/d/report.org" "t.hwpx") "/d/report.hwpx")))

;;;; Merge records and output names

(ert-deftest ort-merge-records-from-table-list-and-headlines ()
  (let ((ctx (ort-test--context "#+NAME: clients
| name | city |
|------+------|
| Ann  | Oslo |
| Bo   | Rome |

#+NAME: ppl
- X
- Y

* People
:PROPERTIES:
:TEMPLATE_FIELD: group
:END:
** Cy
:PROPERTIES:
:City: Lima
:END:
** Di

* Others
** Ed
")))
    (should (equal (mapcar (lambda (r) (alist-get "name" r nil nil #'equal))
                           (office-reader-org-template--merge-records ctx "clients"))
                   '("Ann" "Bo")))
    (should (equal (mapcar (lambda (r) (alist-get "." r nil nil #'equal))
                           (office-reader-org-template--merge-records ctx "ppl"))
                   '("X" "Y")))
    (should (equal (mapcar (lambda (r) (alist-get "title" r nil nil #'equal))
                           (office-reader-org-template--merge-records ctx "group"))
                   '("Cy" "Di")))
    (should (equal (mapcar (lambda (r) (alist-get "title" r nil nil #'equal))
                           (office-reader-org-template--merge-records ctx "Others"))
                   '("Ed")))
    (should-error (office-reader-org-template--merge-records ctx "nothing")
                  :type 'office-reader-org-template-error)))

(ert-deftest ort-output-file-names-are-safe-and-unique ()
  (let* ((ctx (ort-test--context "#+NAME: c
| name | date |
|------+------|
| A/B  | 2026 |
| C    | 2027 |
"))
         (records (office-reader-org-template--merge-records ctx "c"))
         (names (office-reader-org-template--merge-outputs
                 ctx records "out/{{name}}-{{date}}.docx" "/base/")))
    (should (equal names '("/base/out/A-B-2026.docx" "/base/out/C-2027.docx")))
    (should-error (office-reader-org-template--merge-outputs ctx records "out/x.docx" "/base/")
                  :type 'office-reader-org-template-error)))

;;;; Validation report

(ert-deftest ort-validate-tree-lists-unresolved-and-sources ()
  (let* ((ctx (ort-test--context "#+TITLE: T
#+NAME: items
| a | b |
|---+---|
| 1 | 2 |
"))
         (tree (office-reader-org-template--parse "{{title}} {{#items}}{{a}}{{zzz}}{{/items}} {{nope}} {{img:logo}}"))
         (report (office-reader-org-template--validate-tree tree ctx)))
    (should (equal (mapcar (lambda (e) (cons (plist-get e :placeholder) (plist-get e :status))) report)
                   '(("title" . ok) ("items" . ok) ("a" . ok) ("zzz" . missing)
                     ("nope" . missing) ("img:logo" . missing))))
    (should (string-match-p "#\\+TITLE" (plist-get (car report) :source)))
    (should (string-match-p "table" (plist-get (cadr report) :source)))
    (should (string-match-p "items" (plist-get (nth 2 report) :source)))))

(ert-deftest ort-babel-fills-computed-values ()
  (let ((ctx (let ((org-confirm-babel-evaluate nil)
                   (office-reader-org-template-babel t))
               (ort-test--context "#+NAME: calc
#+begin_src emacs-lisp :results value
(+ 20 22)
#+end_src

#+NAME: rows
#+begin_src emacs-lisp :results value
'((n sq) hline (2 4) (3 9))
#+end_src
" t))))
    (let ((scope (office-reader-org-template--global-scope ctx)))
      (should (equal (office-reader-org-template--render-string
                      "{{calc}} {{#rows}}{{n}}:{{sq}} {{/rows}}" scope ctx)
                     "42 2:4 3:9 ")))))

;;;; Word

(defconst ort-test--people-org "#+TITLE: Quarterly
#+AUTHOR: Ada
#+VAR: name Ada
#+NAME: items
| n | p |
|---+---|
| a | 1 |
| b | 2 |
| c | 3 |
")

(ert-deftest ort-word-fills-scalars-paragraph-and-row-sections ()
  (ort-test--with-dir
    (ort-test--make-docx (ort-test--file "t.docx")
                         "Dear {{name}}, {{title}} by {{author}} on {{today}}"
                         "{{#items}}" "Item {{n}} costs {{p}}" "{{/items}}"
                         "Bye" '(:table (("N" "P") ("{{#items}}{{n}}" "{{p}}{{/items}}"))) "end")
    (let* ((files (ort-test--generate (concat "#+TEMPLATE: t.docx\n#+TEMPLATE_OUTPUT: o.docx\n" ort-test--people-org)))
           (text (ort-test--word-text (car files))))
      (should (equal files (list (ort-test--file "o.docx"))))
      (should (string-prefix-p (format "Dear Ada, Quarterly by Ada on %s\nItem a costs 1\nItem b costs 2\nItem c costs 3\nBye\nN\tP\na\t1\nb\t2\nc\t3\n"
                                       (format-time-string "%Y-%m-%d"))
                               text))
      (should-not (string-match-p "{{\\|}}" text)))))

(ert-deftest ort-word-inline-sections-and-escapes ()
  (ort-test--with-dir
    (ort-test--make-docx (ort-test--file "t.docx")
                         "Tags: {{#tags}}[{{.}}] {{/tags}}done" "Literal \\{{name}} and {{!hidden}}shown")
    (let ((text (ort-test--word-text
                 (car (ort-test--generate "#+TEMPLATE: t.docx\n#+NAME: tags\n- x\n- y\n- z\n")))))
      (should (string-prefix-p "Tags: [x] [y] [z] done\nLiteral {{name}} and shown\n" text)))))

(ert-deftest ort-word-conditionals ()
  (ort-test--with-dir
    (ort-test--make-docx (ort-test--file "t.docx")
                         "{{#if vip}}" "VIP area" "{{else}}" "Regular area" "{{/if}}"
                         "Status: {{#unless late}}on time{{/unless}}{{#if late}}late{{/if}}."
                         "{{#if hidden}}" "never shown" "{{/if}}" "Tail"
                         '(:table (("a" "b") ("{{#if hidden}}row" "gone{{/if}}") ("kept" "row"))))
    (let ((text (ort-test--word-text
                 (car (ort-test--generate "#+TEMPLATE: t.docx\n#+VAR: vip yes\n#+VAR: late\n#+VAR: hidden no\n")))))
      (should (string-prefix-p "VIP area\nStatus: on time.\nTail\na\tb\nkept\trow\n" text))
      (should-not (string-match-p "Regular\\|never\\|gone" text)))
    (let ((text (ort-test--word-text
                 (car (ort-test--generate "#+TEMPLATE: t.docx\n#+VAR: vip no\n#+VAR: late 1\n#+VAR: hidden true\n" "u.org")))))
      (should (string-prefix-p "Regular area\nStatus: late.\nnever shown\nTail\na\tb\nrow\tgone\nkept\trow\n" text)))))

(ert-deftest ort-word-empty-section-removes-its-block ()
  (ort-test--with-dir
    (ort-test--make-docx (ort-test--file "t.docx")
                         "Before" "{{#none}}" "Row {{x}}" "{{/none}}" "After"
                         '(:table (("h" "i") ("{{#none}}{{x}}" "{{x}}{{/none}}"))))
    (let ((text (ort-test--word-text
                 (car (ort-test--generate "#+TEMPLATE: t.docx\n#+NAME: none\n| x |\n|---|\n")))))
      (should (string-prefix-p "Before\nAfter\nh\ti\n" text))
      (should-not (string-match-p "Row\\|{{" text)))))

(ert-deftest ort-word-unknown-placeholders-fail-before-writing ()
  (ort-test--with-dir
    (ort-test--make-docx (ort-test--file "t.docx") "Hello {{nobody}} and {{#ghost}}{{x}}{{/ghost}}")
    (let ((err (should-error (ort-test--generate "#+TEMPLATE: t.docx\n#+TEMPLATE_OUTPUT: o.docx\n")
                             :type 'office-reader-org-template-error)))
      (should (string-match-p "{{nobody}}" (error-message-string err)))
      (should (string-match-p "{{ghost}}" (error-message-string err)))
      (should-not (file-exists-p (ort-test--file "o.docx"))))))

(ert-deftest ort-word-leave-and-empty-policies ()
  (ort-test--with-dir
    (ort-test--make-docx (ort-test--file "t.docx") "A {{x}} B {{a}} C {{x}} D {{#if x}}Y{{/if}}{{#a}}{{.}}{{/a}}")
    (let ((leave (ort-test--word-text
                  (car (ort-test--generate "#+TEMPLATE: t.docx\n#+TEMPLATE_MISSING: leave\n#+VAR: a 1\n" "l.org"))))
          (empty (ort-test--word-text
                  (car (ort-test--generate "#+TEMPLATE: t.docx\n#+TEMPLATE_OUTPUT: e.docx\n#+TEMPLATE_MISSING: empty\n#+VAR: a 1\n" "e.org")))))
      (should (string-prefix-p "A {{x}} B 1 C {{x}} D 1\n" leave))
      (should (string-prefix-p "A  B 1 C  D 1\n" empty)))))

(provide 'office-reader-org-template-test)
;;; office-reader-org-template-test.el ends here
