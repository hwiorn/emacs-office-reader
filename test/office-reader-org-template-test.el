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
    (ort-test--make-docx (ort-test--file "tpl.docx")
                         "Dear {{name}}, {{title}} by {{author}} on {{today}}"
                         "{{#items}}" "Item {{n}} costs {{p}}" "{{/items}}"
                         "Bye" '(:table (("N" "P") ("{{#items}}{{n}}" "{{p}}{{/items}}"))) "end")
    (let* ((files (ort-test--generate (concat "#+TEMPLATE: tpl.docx\n#+TEMPLATE_OUTPUT: o.docx\n" ort-test--people-org)))
           (text (ort-test--word-text (car files))))
      (should (equal files (list (ort-test--file "o.docx"))))
      (should (string-prefix-p (format "Dear Ada, Quarterly by Ada on %s\nItem a costs 1\nItem b costs 2\nItem c costs 3\nBye\nN\tP\na\t1\nb\t2\nc\t3\n"
                                       (format-time-string "%Y-%m-%d"))
                               text))
      (should-not (string-match-p "{{\\|}}" text)))))

(ert-deftest ort-word-inline-sections-and-escapes ()
  (ort-test--with-dir
    (ort-test--make-docx (ort-test--file "tpl.docx")
                         "Tags: {{#tags}}[{{.}}] {{/tags}}done" "Literal \\{{name}} and {{!hidden}}shown")
    (let ((text (ort-test--word-text
                 (car (ort-test--generate "#+TEMPLATE: tpl.docx\n#+NAME: tags\n- x\n- y\n- z\n")))))
      (should (string-prefix-p "Tags: [x] [y] [z] done\nLiteral {{name}} and shown\n" text)))))

(ert-deftest ort-word-conditionals ()
  (ort-test--with-dir
    (ort-test--make-docx (ort-test--file "tpl.docx")
                         "{{#if vip}}" "VIP area" "{{else}}" "Regular area" "{{/if}}"
                         "Status: {{#unless late}}on time{{/unless}}{{#if late}}late{{/if}}."
                         "{{#if hidden}}" "never shown" "{{/if}}" "Tail"
                         '(:table (("a" "b") ("{{#if hidden}}row" "gone{{/if}}") ("kept" "row"))))
    (let ((text (ort-test--word-text
                 (car (ort-test--generate "#+TEMPLATE: tpl.docx\n#+VAR: vip yes\n#+VAR: late\n#+VAR: hidden no\n")))))
      (should (string-prefix-p "VIP area\nStatus: on time.\nTail\na\tb\nkept\trow\n" text))
      (should-not (string-match-p "Regular\\|never\\|gone" text)))
    (let ((text (ort-test--word-text
                 (car (ort-test--generate "#+TEMPLATE: tpl.docx\n#+VAR: vip no\n#+VAR: late 1\n#+VAR: hidden true\n" "u.org")))))
      (should (string-prefix-p "Regular area\nStatus: late.\nnever shown\nTail\na\tb\nrow\tgone\nkept\trow\n" text)))))

(ert-deftest ort-word-empty-section-removes-its-block ()
  (ort-test--with-dir
    (ort-test--make-docx (ort-test--file "tpl.docx")
                         "Before" "{{#none}}" "Row {{x}}" "{{/none}}" "After"
                         '(:table (("h" "i") ("{{#none}}{{x}}" "{{x}}{{/none}}"))))
    (let ((text (ort-test--word-text
                 (car (ort-test--generate "#+TEMPLATE: tpl.docx\n#+NAME: none\n| x |\n|---|\n")))))
      (should (string-prefix-p "Before\nAfter\nh\ti\n" text))
      (should-not (string-match-p "Row\\|{{" text)))))

(ert-deftest ort-word-unknown-placeholders-fail-before-writing ()
  (ort-test--with-dir
    (ort-test--make-docx (ort-test--file "tpl.docx") "Hello {{nobody}} and {{#ghost}}{{x}}{{/ghost}}")
    (let ((err (should-error (ort-test--generate "#+TEMPLATE: tpl.docx\n#+TEMPLATE_OUTPUT: o.docx\n")
                             :type 'office-reader-org-template-error)))
      (should (string-match-p "{{nobody}}" (error-message-string err)))
      (should (string-match-p "{{ghost}}" (error-message-string err)))
      (should-not (file-exists-p (ort-test--file "o.docx"))))))

(ert-deftest ort-word-leave-and-empty-policies ()
  (ort-test--with-dir
    (ort-test--make-docx (ort-test--file "tpl.docx") "A {{x}} B {{a}} C {{x}} D {{#if x}}Y{{/if}}{{#a}}{{.}}{{/a}}")
    (let ((leave (ort-test--word-text
                  (car (ort-test--generate "#+TEMPLATE: tpl.docx\n#+TEMPLATE_MISSING: leave\n#+VAR: a 1\n" "l.org"))))
          (empty (ort-test--word-text
                  (car (ort-test--generate "#+TEMPLATE: tpl.docx\n#+TEMPLATE_OUTPUT: e.docx\n#+TEMPLATE_MISSING: empty\n#+VAR: a 1\n" "e.org")))))
      (should (string-prefix-p "A {{x}} B 1 C {{x}} D 1\n" leave))
      (should (string-prefix-p "A  B 1 C  D 1\n" empty)))))

(ert-deftest ort-word-rich-subtree-keeps-formatting-tables-and-images ()
  (ort-test--with-dir
    (ort-test--fixture "logo.png")
    (ort-test--make-docx (ort-test--file "tpl.docx") "Intro" "{{summary}}" "Outro")
    (let* ((out (car (ort-test--generate "#+TEMPLATE: tpl.docx
* Summary
:PROPERTIES:
:TEMPLATE_FIELD: summary
:END:
Some *bold* words and /slanted/ ones.

| k | v |
|---+---|
| x | 1 |

[[file:logo.png]]
")))
           (text (ort-test--word-text out))
           (html (ort-test--word-html out)))
      (should (string-prefix-p "Intro\nSome bold words" text))
      (should (string-match-p "Some bold words and slanted ones\\." text))
      (should (string-match-p "k\tv\nx\t1" text))
      (should (string-match-p "<strong>[^<]*\\(<[^>]*>\\)*bold" html))
      (should (string-match-p "<table" html))
      (should (string-match-p "<img" html))
      (should (string-match-p "Outro" text))
      (should-not (string-match-p "{{" text)))))

(ert-deftest ort-word-pictures-from-org-links-and-vars ()
  (ort-test--with-dir
    (ort-test--fixture "logo.png")
    (ort-test--make-docx (ort-test--file "tpl.docx") "Logo: {{img:logo}}" "Again: {{img:mark}}" "File: {{img:logo.png}}")
    (let* ((out (car (ort-test--generate "#+TEMPLATE: tpl.docx
#+VAR: mark [[file:logo.png]]
#+NAME: logo
[[file:logo.png]]
")))
           (members (ort-test--unzip-list out)))
      (should (>= (length (cl-remove-if-not (lambda (m) (string-prefix-p "word/media/" m)) members)) 1))
      (should (= 3 (with-temp-buffer
                     (insert (ort-test--unzip out "word/document.xml"))
                     (how-many "<w:drawing" (point-min) (point-max)))))
      (should-not (string-match-p "{{" (ort-test--word-text out))))
    (should-error (ort-test--generate "#+TEMPLATE: tpl.docx\n#+VAR: mark nothing\n#+NAME: logo\n[[file:absent.png]]\n" "m.org")
                  :type 'office-reader-org-template-error)))

(ert-deftest ort-word-headers-controls-and-formatting ()
  (ort-test--with-dir
    (ort-test--make-docx (ort-test--file "tpl.docx") '(:header "Report {{title}}") "Body {{name}}" '(:control "City" "city"))
    (let* ((out (car (ort-test--generate "#+TEMPLATE: tpl.docx\n#+TITLE: Q4\n#+VAR: name Ada\n#+VAR: city Seoul\n")))
           (members (ort-test--unzip-list out)))
      (should (cl-some (lambda (m) (and (string-match-p "word/header[0-9]*\\.xml" m)
                                        (string-match-p "Report Q4" (ort-test--unzip out m))))
                       members))
      (should (string-match-p "Body Ada\nCity: Seoul" (ort-test--word-text out))))))

(ert-deftest ort-word-merge-fields-use-the-engine-merge ()
  (ort-test--with-dir
    (ort-test--make-docx (ort-test--file "tpl.docx") "Hello" '(:fields "name" "city"))
    (let* ((out (car (ort-test--generate "#+TEMPLATE: tpl.docx\n#+VAR: name Ada\n#+VAR: city Oslo\n")))
           (text (ort-test--word-text out)))
      (should (string-match-p "\\[Ada\\] \\[Oslo\\]" text))
      (should-not (string-match-p "«" text)))))

(defconst ort-test--clients-org "#+TEMPLATE: tpl.docx
#+MERGE_SOURCE: clients
#+MERGE_OUTPUT: out/{{name}}-{{@index}}.docx
#+VAR: sender Bo
#+NAME: clients
| name | city |
|------+------|
| Ann  | Oslo |
| Cy   | Rome |
| Di   | Lima |
")

(ert-deftest ort-word-mail-merge-writes-one-document-per-record ()
  (ort-test--with-dir
    (ort-test--make-docx (ort-test--file "tpl.docx") "Dear {{name}} of {{city}}" "From {{sender}}")
    (let ((files (ort-test--generate ort-test--clients-org)))
      (should (equal files (mapcar #'ort-test--file '("out/Ann-1.docx" "out/Cy-2.docx" "out/Di-3.docx"))))
      (should (string-prefix-p "Dear Ann of Oslo\nFrom Bo\n" (ort-test--word-text (nth 0 files))))
      (should (string-prefix-p "Dear Cy of Rome\nFrom Bo\n" (ort-test--word-text (nth 1 files))))
      (should (string-prefix-p "Dear Di of Lima\nFrom Bo\n" (ort-test--word-text (nth 2 files)))))))

(ert-deftest ort-word-mail-merge-combined-document-has-page-breaks ()
  (ort-test--with-dir
    (ort-test--make-docx (ort-test--file "tpl.docx") "Dear {{name}} of {{city}}" "From {{sender}}"
                         '(:table (("{{#pets}}{{p}}" "x{{/pets}}"))))
    (let* ((files (ort-test--generate
                   (concat (replace-regexp-in-string "#\\+MERGE_OUTPUT:.*\n" "#+MERGE_COMBINE: t\n#+TEMPLATE_OUTPUT: all.docx\n"
                                                      ort-test--clients-org)
                           "#+NAME: pets\n| p |\n|---|\n| cat |\n| dog |\n")))
           (text (ort-test--word-text (car files)))
           (xml (ort-test--unzip (car files) "word/document.xml")))
      (should (equal files (list (ort-test--file "all.docx"))))
      (should (string-match-p (mapconcat #'identity '("Dear Ann of Oslo" "From Bo" "cat" "dog" "Dear Cy of Rome"
                                                       "From Bo" "cat" "dog" "Dear Di of Lima")
                                         "\\(?:.\\|\n\\)*")
                              text))
      (should (>= (with-temp-buffer (insert xml) (how-many "w:br w:type=\"page\"\\|<w:pageBreakBefore" (point-min) (point-max))) 2)))))

(ert-deftest ort-word-outputs-odt-pdf-and-from-dotx ()
  (ort-test--with-dir
    (ort-test--make-docx (ort-test--file "tpl.dotx") "Hello {{name}}")
    (let* ((files (ort-test--generate "#+TEMPLATE: tpl.dotx\n#+TEMPLATE_OUTPUT: a.odt\n#+TEMPLATE: tpl.dotx\n#+TEMPLATE_OUTPUT: b.pdf\n#+TEMPLATE: tpl.dotx\n#+VAR: name Ada\n")))
      (should (equal (mapcar #'file-name-nondirectory files) '("a.odt" "b.pdf" "t.docx")))
      (should (string-match-p "Hello Ada" (ort-test--word-text (nth 0 files))))
      (should (string-prefix-p "%PDF" (with-temp-buffer (insert-file-contents-literally (nth 1 files) nil 0 8) (buffer-string))))
      (should (string-match-p "Hello Ada" (ort-test--word-text (nth 2 files)))))))

;;;; PowerPoint

(ert-deftest ort-deck-fills-text-notes-and-tables ()
  (ort-test--with-dir
    (ort-test--make-pptx (ort-test--file "tpl.pptx")
                         '(:title "Report {{title}}" :body "By {{author}}\nOn {{today}}" :notes "Note for {{name}}"
                           :table (("k" "{{name}}") ("a\\{{lit}}" "{{!c}}z"))))
    (let* ((out (car (ort-test--generate "#+TEMPLATE: tpl.pptx\n#+TITLE: Q4\n#+AUTHOR: Ada\n#+VAR: name Bo\n")))
           (slide (car (ort-test--deck-slides out))))
      (should (member "Report Q4" (plist-get slide :texts)))
      (should (member (format "By Ada\nOn %s" (format-time-string "%Y-%m-%d")) (plist-get slide :texts)))
      (should (equal (plist-get slide :notes) "Note for Bo"))
      (should (member "Bo" (plist-get slide :texts)))
      (should (member "a{{lit}}" (plist-get slide :texts)))
      (should (member "z" (plist-get slide :texts)))
      (should-not (cl-some (lambda (text) (and (not (equal text "a{{lit}}")) (string-match-p "{{" text))) (plist-get slide :texts))))))

(ert-deftest ort-deck-repeats-slides-and-table-rows-and-drops-slides ()
  (ort-test--with-dir
    (ort-test--make-pptx (ort-test--file "tpl.pptx")
                         '(:title "Intro {{title}}")
                         '(:title "Item {{n}}" :body "costs {{p}}" :notes "{{#items}}{{/items}}")
                         '(:title "Table" :table (("N" "P") ("{{#items}}{{n}}" "{{p}}{{/items}}")))
                         '(:title "Secret" :notes "{{#if secret}}{{/if}}")
                         '(:title "Open" :notes "{{#unless secret}}{{/unless}}")
                         '(:title "End"))
    (let* ((out (car (ort-test--generate (concat "#+TEMPLATE: tpl.pptx\n#+VAR: secret\n" ort-test--people-org))))
           (slides (ort-test--deck-slides out)))
      (should (equal (mapcar (lambda (s) (car (plist-get s :texts))) slides)
                     '("Intro Quarterly" "Item a" "Item b" "Item c" "Table" "Open" "End")))
      (should (member "costs 2" (plist-get (nth 2 slides) :texts)))
      (should (equal (plist-get (nth 1 slides) :notes) ""))
      (let ((table (cdr (plist-get (nth 4 slides) :texts))))
        (should (equal table '("N" "P" "a" "1" "b" "2" "c" "3")))))))

(ert-deftest ort-deck-pictures-and-combined-merge ()
  (ort-test--with-dir
    (ort-test--fixture "logo.png")
    (ort-test--make-pptx (ort-test--file "tpl.pptx") '(:title "Hi {{name}}" :picture t) '(:title "Last"))
    (let* ((out (car (ort-test--generate (concat "#+TEMPLATE: tpl.pptx\n#+TEMPLATE_OUTPUT: all.pptx\n#+MERGE_SOURCE: clients\n#+MERGE_COMBINE: t\n#+NAME: logo\n[[file:logo.png]]\n"
                                                 "#+NAME: clients\n| name |\n|------|\n| Ann |\n| Bo |\n"))))
           (slides (ort-test--deck-slides out)))
      (should (equal (mapcar (lambda (s) (car (plist-get s :texts))) slides) '("Hi Ann" "Last" "Hi Bo" "Last")))
      (should (member "picture" (plist-get (car slides) :kinds)))
      (should (member "picture" (plist-get (nth 2 slides) :kinds)))
      (should-not (cl-some (lambda (s) (cl-some (lambda (text) (string-match-p "{{" text)) (plist-get s :texts))) slides)))))

;;;; Excel

(ert-deftest ort-xlsx-fills-cells-repeats-rows-and-keeps-formats ()
  (ort-test--with-dir
    (ort-test--make-xlsx (ort-test--file "tpl.xlsx")
                         '("Data" (("Report {{title}}" "by {{author}}")
                                   ("{{#items}}{{n}}" "{{p}}{{/items}}")
                                   ("" "")
                                   ("total" "=SUM(B2:B3)")
                                   ("{{#if hidden}}x" "y{{/if}}")
                                   ("{{#unless hidden}}shown" "ok{{/unless}}"))
                           :bold-row 2)
                         '("Other" (("{{name}}" "{{#none}}{{x}}{{/none}}"))))
    (let* ((out (car (ort-test--generate (concat "#+TEMPLATE: tpl.xlsx\n#+VAR: hidden no\n#+NAME: none\n| x |\n|---|\n" ort-test--people-org))))
           (sheets (ort-test--xlsx-sheets out))
           (rows (cdr (assoc "Data" sheets))))
      (should (equal (mapcar #'car sheets) '("Data" "Other")))
      (should (equal (nth 0 rows) '("Report Quarterly" "by Ada")))
      (should (equal (cl-subseq rows 1 4) '(("a" 1.0) ("b" 2.0) ("c" 3.0))))
      (should (equal (nth 4 rows) '("" "")))
      (should (equal (nth 5 rows) '("total" 6.0)))
      (should (equal (nth 6 rows) '("shown" "ok")))
      (should (= (length rows) 7))
      (should-not (cdr (assoc "Other" sheets))))))

(ert-deftest ort-xlsx-combined-merge-copies-sheets-per-record ()
  (ort-test--with-dir
    (ort-test--make-xlsx (ort-test--file "tpl.xlsx") '("Card" (("{{name}}" "{{city}}"))))
    (let* ((out (car (ort-test--generate (concat "#+TEMPLATE: tpl.xlsx\n#+TEMPLATE_OUTPUT: all.xlsx\n#+MERGE_SOURCE: clients\n#+MERGE_COMBINE: t\n"
                                                 "#+NAME: clients\n| name | city |\n|---+---|\n| Ann | Oslo |\n| Bo | Rome |\n"))))
           (sheets (ort-test--xlsx-sheets out)))
      (should (equal sheets '(("Card 1" ("Ann" "Oslo")) ("Card 2" ("Bo" "Rome"))))))))

;;;; Hangul

(ert-deftest ort-hwpx-fills-text-placeholders ()
  (ort-test--with-dir
    (ort-test--make-hwpx (ort-test--file "tpl.hwpx") "제목 {{title}} / {{author}}" "{{author}} 님께 \\{{raw}}{{!c}}" "가나다 {{city}}")
    (let* ((out (car (ort-test--generate "#+TEMPLATE: tpl.hwpx\n#+TITLE: 보고서\n#+AUTHOR: 홍길동\n#+VAR: city 서울\n")))
           (text (ort-test--hwp-text out)))
      (should (equal (file-name-nondirectory out) "t.hwpx"))
      (should (string-prefix-p "제목 보고서 / 홍길동\n홍길동 님께 {{raw}}\n가나다 서울\n" text)))))

(ert-deftest ort-hwpx-reports-what-it-cannot-fill ()
  (ort-test--with-dir
    (ort-test--make-hwpx (ort-test--file "tpl.hwpx") "{{#items}}" "{{n}}" "{{/items}}")
    (let ((err (should-error (ort-test--generate (concat "#+TEMPLATE: tpl.hwpx\n" ort-test--people-org))
                             :type 'office-reader-org-template-error)))
      (should (string-match-p "{{#items}}.*cannot be filled in a Hangul" (error-message-string err))))
    (ort-test--make-hwpx (ort-test--file "one.hwpx") "{{name}}")
    (let ((err (should-error (ort-test--generate (concat "#+TEMPLATE: one.hwpx\n#+MERGE_SOURCE: items\n#+MERGE_COMBINE: t\n" ort-test--people-org) "c.org")
                             :type 'office-reader-org-template-error)))
      (should (string-match-p "combined merge" (error-message-string err))))))

(ert-deftest ort-hwpx-mail-merge-per-record ()
  (ort-test--with-dir
    (ort-test--make-hwpx (ort-test--file "tpl.hwpx") "{{n}}: {{p}}")
    (let ((files (ort-test--generate (concat "#+TEMPLATE: tpl.hwpx\n#+MERGE_SOURCE: items\n#+MERGE_OUTPUT: m/{{n}}.hwpx\n" ort-test--people-org))))
      (should (equal (mapcar #'file-name-nondirectory files) '("a.hwpx" "b.hwpx" "c.hwpx")))
      (should (string-prefix-p "b: 2" (ort-test--hwp-text (nth 1 files)))))))

;;;; Automation

(ert-deftest ort-report-shows-the-source-of-each-placeholder ()
  (ort-test--with-dir
    (ort-test--make-docx (ort-test--file "tpl.docx") "{{title}} {{nobody}}" "{{#items}}{{n}}{{wrong}}{{/items}}" '(:fields "city"))
    (let* ((org (ort-test--org "t.org" (concat "#+TEMPLATE: tpl.docx\n#+VAR: city Rome\n" ort-test--people-org)))
           (report (with-current-buffer (find-file-noselect org)
                     (unwind-protect (office-reader-org-template-validate) (kill-buffer))))
           (entries (plist-get (car report) :entries))
           (status (lambda (name) (plist-get (cl-find name entries :key (lambda (e) (plist-get e :placeholder)) :test #'equal) :status))))
      (should (equal (plist-get (car report) :outputs) (list (ort-test--file "t.docx"))))
      (should (eq (funcall status "title") 'ok))
      (should (eq (funcall status "items") 'ok))
      (should (eq (funcall status "n") 'ok))
      (should (eq (funcall status "nobody") 'missing))
      (should (eq (funcall status "wrong") 'missing))
      (should (eq (funcall status "city") 'ok))
      (should (string-match-p "#\\+TITLE" (plist-get (cl-find "title" entries :key (lambda (e) (plist-get e :placeholder)) :test #'equal) :source)))
      (should (= 2 (office-reader-org-template--problems report)))
      (let ((text (office-reader-org-template--format-report report)))
        (should (string-match-p "missing +{{nobody}}" text))
        (should (string-match-p "ok +«city» +#\\+VAR:" text))))))

(ert-deftest ort-report-marks-what-hangul-cannot-fill ()
  (ort-test--with-dir
    (ort-test--make-hwpx (ort-test--file "tpl.hwpx") "{{#items}}" "{{n}}" "{{/items}}")
    (let* ((org (ort-test--org "t.org" (concat "#+TEMPLATE: tpl.hwpx\n" ort-test--people-org)))
           (report (with-current-buffer (find-file-noselect org)
                     (unwind-protect (office-reader-org-template-validate) (kill-buffer))))
           (entries (plist-get (car report) :entries)))
      (should (eq (plist-get (car entries) :status) 'unsupported)))))

(ert-deftest ort-batch-writes-skips-current-and-exits-nonzero-on-errors ()
  (ort-test--with-dir
    (ort-test--make-docx (ort-test--file "tpl.docx") "Hello {{name}}")
    (let* ((org (ort-test--org "t.org" "#+TEMPLATE: tpl.docx\n#+VAR: name Ada\n"))
           (out (ort-test--file "t.docx"))
           (first (ort-test--run-batch org)))
      (should (= 0 (car first)))
      (should (string-match-p "written .*t\\.docx" (cdr first)))
      (should (string-match-p "Hello Ada" (ort-test--word-text out)))
      (let ((second (ort-test--run-batch org)))
        (should (= 0 (car second)))
        (should (string-match-p "up to date .*t\\.docx" (cdr second))))
      (set-file-times out (time-subtract (current-time) 100))
      (set-file-times org (time-subtract (current-time) 50))
      (should (string-match-p "written" (cdr (ort-test--run-batch org))))
      (set-file-times out (current-time))
      (set-file-times (ort-test--file "tpl.docx") (time-add (current-time) 10))
      (should (string-match-p "written" (cdr (ort-test--run-batch org))))
      (set-file-times out (time-add (current-time) 20))
      (should (string-match-p "up to date" (cdr (ort-test--run-batch org))))
      (should (string-match-p "written" (cdr (ort-test--run-batch org "--force"))))
      (let ((dry (ort-test--run-batch org "--dry-run")))
        (should (= 0 (car dry)))
        (should (string-match-p "ok +{{name}} +#\\+VAR:" (cdr dry))))
      (let ((bad (ort-test--org "bad.org" "#+TEMPLATE: tpl.docx\n")))
        (let ((result (ort-test--run-batch bad)))
          (should (= 1 (car result)))
          (should (string-match-p "{{name}}" (cdr result))))
        (let ((result (ort-test--run-batch bad "--dry-run")))
          (should (= 1 (car result)))
          (should (string-match-p "missing +{{name}}" (cdr result)))))
      (let ((result (ort-test--run-batch (ort-test--org "none.org" "#+TITLE: x\n"))))
        (should (= 1 (car result)))
        (should (string-match-p "no #\\+TEMPLATE" (cdr result))))
      (should (= 1 (car (ort-test--run-batch org "--bogus")))))))

(ert-deftest ort-script-and-make-pattern-regenerate-only-stale-outputs ()
  (ort-test--with-dir
    (ort-test--make-docx (ort-test--file "tpl.docx") "Hello {{name}}")
    (let* ((org (ort-test--org "t.org" "#+TEMPLATE: tpl.docx\n#+VAR: name Ada\n"))
           (plain (ort-test--org "plain.org" "#+TITLE: no template\n"))
           (result (ort-test--run-script org plain)))
      (should (= 0 (car result)))
      (should (string-match-p "written" (cdr result)))
      (should (string-match-p "plain.org: no #\\+TEMPLATE:, skipped" (cdr result)))
      (should (string-match-p "up to date" (cdr (ort-test--run-script org))))
      (should (string-match-p "written" (cdr (ort-test--run-script "-f" org))))
      (should (string-match-p "ok +{{name}}" (cdr (ort-test--run-script "-n" org))))
      (should (string-match-p "t\\.docx" (cdr (ort-test--run-script "-r" ort-test--dir))))
      (let* ((mk (expand-file-name "../tools/org2office-merge.mk"
                                   (file-name-directory (locate-library "office-reader-org-template"))))
             (run (lambda () (with-temp-buffer
                               (call-process "make" nil t nil "-C" ort-test--dir "-f" mk "t.merged")
                               (buffer-string)))))
        (should (string-match-p "org2office-merge" (funcall run)))
        (should-not (string-match-p "org2office-merge" (funcall run)))
        (set-file-times org (time-add (current-time) 5))
        (should (string-match-p "org2office-merge" (funcall run)))))))

(ert-deftest ort-auto-mode-regenerates-on-save ()
  (ort-test--with-dir
    (ort-test--make-docx (ort-test--file "tpl.docx") "Hello {{name}}")
    (let ((org (ort-test--org "t.org" "#+TEMPLATE: tpl.docx\n#+VAR: name Ada\n"))
          (out (ort-test--file "t.docx")))
      (with-current-buffer (find-file-noselect org)
        (unwind-protect
            (progn
              (office-reader-org-template-auto-mode 1)
              (should-not (file-exists-p out))
              (set-buffer-modified-p t)
              (save-buffer)
              (should (string-match-p "Hello Ada" (ort-test--word-text out)))
              (goto-char (point-min))
              (re-search-forward "Ada")
              (replace-match "Bo")
              (save-buffer)
              (should (string-match-p "Hello Bo" (ort-test--word-text out)))
              (office-reader-org-template-auto-mode -1)
              (goto-char (point-min))
              (re-search-forward "Bo")
              (replace-match "Cy")
              (save-buffer)
              (should (string-match-p "Hello Bo" (ort-test--word-text out)))
              (office-reader-org-template-auto-mode 1)
              (goto-char (point-min))
              (re-search-forward "^#\\+VAR:.*\n")
              (replace-match "")
              (let ((messages (with-temp-buffer
                                (cl-letf (((symbol-function 'message)
                                           (lambda (fmt &rest args) (insert (apply #'format fmt args) "\n"))))
                                  (save-buffer))
                                (buffer-string))))
                (should (string-match-p "Org template:" messages))))
          (set-buffer-modified-p nil)
          (kill-buffer))))))

(ert-deftest ort-babel-results-feed-the-template ()
  (ort-test--with-dir
    (ort-test--make-docx (ort-test--file "tpl.docx") "Total {{total}}" "{{#squares}}{{n}}={{sq}}" "{{/squares}}")
    (let* ((org "#+TEMPLATE: tpl.docx
#+TEMPLATE_BABEL: t

#+NAME: total
#+begin_src emacs-lisp :results value
(* 6 7)
#+end_src

#+NAME: squares
#+begin_src emacs-lisp :results value
(cons '(n sq) (cons 'hline (mapcar (lambda (i) (list i (* i i))) '(1 2 3))))
#+end_src
")
           (text (let ((org-confirm-babel-evaluate nil))
                   (ort-test--word-text (car (ort-test--generate org))))))
      (should (string-prefix-p "Total 42\n1=1\n2=4\n3=9\n" text))
      (should-not (string-match-p "#\\+RESULTS" (with-temp-buffer (insert-file-contents (ort-test--file "t.org")) (buffer-string)))))
    (let ((err (should-error (let ((org-confirm-babel-evaluate t))
                               (ort-test--generate "#+TEMPLATE: tpl.docx\n#+TEMPLATE_BABEL: t\n#+NAME: x\n#+begin_src emacs-lisp\n1\n#+end_src\n" "c.org"))
                             :type 'office-reader-org-template-error)))
      (should (string-match-p "org-confirm-babel-evaluate" (error-message-string err))))))

(ert-deftest ort-interactive-generate-asks-for-what-the-buffer-lacks ()
  (ort-test--with-dir
    (ort-test--make-docx (ort-test--file "tpl.docx") "Dear {{name}}")
    (let ((org (ort-test--org "t.org" "#+NAME: people\n| name |\n|------|\n| Ann |\n| Bo |\n"))
          (answers (list "people" "out/{{name}}.docx")))
      (with-current-buffer (find-file-noselect org)
        (unwind-protect
            (let ((files (cl-letf (((symbol-function 'read-file-name) (lambda (&rest _) (ort-test--file "tpl.docx")))
                                   ((symbol-function 'completing-read) (lambda (&rest _) (pop answers)))
                                   ((symbol-function 'read-string) (lambda (&rest _) (pop answers))))
                           (office-reader-org-template-generate))))
              (should (equal files (mapcar #'ort-test--file '("out/Ann.docx" "out/Bo.docx"))))
              (should (string-prefix-p "Dear Bo" (ort-test--word-text (cadr files)))))
          (kill-buffer))))))

(provide 'office-reader-org-template-test)
;;; office-reader-org-template-test.el ends here
