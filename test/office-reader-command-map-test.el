;;; office-reader-command-map-test.el --- Tests for the command map  -*- lexical-binding: t; -*-

(require 'ert)
(require 'office-reader-command-map)

(defconst ocm-test--engine
  '((source . "fixture") (rev . "0")
    (commands . [((id . "format.bold") (label . "Bold") (menu . ["Home" "Font"]))
                 ((id . "format.italic") (label . "Italic") (menu . ["Home" "Font"]))
                 ((id . "debug.dump") (label . "Dump") (menu . []))])))

(defconst ocm-test--targets '((text selection table-cell) (text-range)))

(defun ocm-test--problems (rows)
  (office-reader-command-map-problems
   rows ocm-test--engine (car ocm-test--targets) (cadr ocm-test--targets)))

(defconst ocm-test--valid
  '((:id "format.bold" :ko "굵게" :keys (:mac "s-b") :context (text selection))
    (:id "format.italic" :ko "기울임꼴" :keys (:mac "s-i"))
    (:id "debug.dump" :hidden "engine diagnostics")
    (:id "ui.zoom-in" :ko "확대" :mode both :keys (:office "C-+"))))

(ert-deftest ocm-valid-map-has-no-problems ()
  (should (null (ocm-test--problems ocm-test--valid))))

(ert-deftest ocm-missing-engine-command-is-reported ()
  (let ((rows (seq-remove (lambda (r) (equal (plist-get r :id) "format.italic"))
                          ocm-test--valid)))
    (should (member '(missing "format.italic") (ocm-test--problems rows)))))

(ert-deftest ocm-unknown-engine-id-is-reported ()
  (let ((rows (cons '(:id "format.blink" :ko "깜박임") ocm-test--valid)))
    (should (member '(unknown-id "format.blink") (ocm-test--problems rows)))))

(ert-deftest ocm-duplicate-row-is-reported ()
  (let ((rows (cons '(:id "format.bold" :ko "굵게") ocm-test--valid)))
    (should (member '(duplicate-row "format.bold") (ocm-test--problems rows)))))

(ert-deftest ocm-missing-korean-label-is-reported ()
  (let ((rows (cons '(:id "ui.zoom-out" :mode both) ocm-test--valid)))
    (should (member '(missing-ko "ui.zoom-out") (ocm-test--problems rows)))))

(ert-deftest ocm-key-clash-within-one-layer-is-reported ()
  (let ((rows (cons '(:id "ui.find" :ko "찾기" :mode both :keys (:office "s-b"))
                    ocm-test--valid)))
    (should (member '(key-clash main "s-b" ("format.bold" "ui.find"))
                    (ocm-test--problems rows)))))

(ert-deftest ocm-same-key-in-different-layers-is-allowed ()
  (let ((rows (cons '(:id "ui.find" :ko "찾기" :mode both :keys (:cua "s-b"))
                    ocm-test--valid)))
    (should (null (ocm-test--problems rows)))))

(ert-deftest ocm-evil-key-clash-is-per-state ()
  (let ((clash (append '((:id "ui.a" :ko "가" :mode both :evil (:normal "g b"))
                         (:id "ui.b" :ko "나" :mode both :evil (:normal "g b")))
                       ocm-test--valid))
        (ok (append '((:id "ui.a" :ko "가" :mode both :evil (:normal "g b"))
                      (:id "ui.b" :ko "나" :mode both :evil (:visual "g b")))
                    ocm-test--valid)))
    (should (member '(key-clash evil-normal "g b" ("ui.a" "ui.b"))
                    (ocm-test--problems clash)))
    (should (null (ocm-test--problems ok)))))

(ert-deftest ocm-invalid-kbd-string-is-reported ()
  (let ((rows (cons '(:id "ui.bad" :ko "잘못" :mode both :keys (:emacs "C-"))
                    ocm-test--valid)))
    (should (member '(bad-key "ui.bad" "C-") (ocm-test--problems rows)))))

(ert-deftest ocm-shift-cmd-letters-must-be-written-as-super-uppercase ()
  (dolist (bad '("S-s-z" "M-S-s-g" "C-S-s-a" "C-x S-s-q"))
    (let ((rows (cons `(:id "ui.shifted" :ko "시프트" :mode both :keys (:mac ,bad))
                      ocm-test--valid)))
      (should (member `(shift-super-letter "ui.shifted" ,bad) (ocm-test--problems rows)))))
  (dolist (good '("s-Z" "M-s-G" "S-s-<f2>" "s-S" "S-C-a"))
    (let ((rows (cons `(:id "ui.shifted" :ko "시프트" :mode both :keys (:mac ,good))
                      ocm-test--valid)))
      (should-not (cl-find 'shift-super-letter (ocm-test--problems rows) :key #'car)))))

(ert-deftest ocm-unknown-context-and-embark-targets-are-reported ()
  (let ((rows (cons '(:id "ui.x" :ko "엑스" :mode both :context (galaxy) :embark (star))
                    ocm-test--valid)))
    (should (member '(unknown-context "ui.x" galaxy) (ocm-test--problems rows)))
    (should (member '(unknown-embark "ui.x" star) (ocm-test--problems rows)))))

(ert-deftest ocm-unreachable-visible-command-is-reported ()
  (let ((rows (cons '(:id "ui.lonely" :ko "외톨이" :mode both) ocm-test--valid)))
    (should (member '(unreachable "ui.lonely") (ocm-test--problems rows)))))

(ert-deftest ocm-engine-menu-path-counts-as-reachable ()
  (let ((rows (cons '(:id "format.italic" :ko "기울임꼴")
                    (seq-remove (lambda (r) (equal (plist-get r :id) "format.italic"))
                                ocm-test--valid))))
    (should (null (ocm-test--problems rows)))))

(ert-deftest ocm-mouse-unreachable-lists-rows-without-menu-context-or-strip ()
  (let* ((rows (append '((:id "ui.keys-only" :ko "키만" :mode both :keys (:emacs "C-c C-q"))
                         (:id "ui.on-strip" :ko "띠" :mode both :strip t)
                         (:id "ui.in-menu" :ko "메뉴" :mode both :menu ("View"))
                         (:id "ui.in-context" :ko "문맥" :mode both :context (text))
                         (:id "ui.gesture" :ko "제스처" :mode both :keys (:emacs "C-c C-g"))
                         (:id "ui.hidden-one" :ko "숨김" :hidden "internal"))
                       ocm-test--valid)))
    (should (equal (office-reader-command-map-mouse-unreachable rows ocm-test--engine)
                   '("ui.keys-only" "ui.gesture" "ui.zoom-in")))
    (should (equal (office-reader-command-map-mouse-unreachable
                    rows ocm-test--engine (lambda (id) (member id '("ui.gesture" "ui.zoom-in"))))
                   '("ui.keys-only")))))

(ert-deftest ocm-mouse-unreachable-counts-the-engine-menu-path ()
  (should-not (office-reader-command-map-mouse-unreachable
               '((:id "format.italic" :ko "기울임꼴")) ocm-test--engine)))

(ert-deftest ocm-bad-mode-is-reported ()
  (let ((rows (cons '(:id "ui.m" :ko "모드" :mode sometimes :keys (:emacs "C-c C-m"))
                    ocm-test--valid)))
    (should (member '(bad-mode "ui.m" sometimes) (ocm-test--problems rows)))))

(ert-deftest ocm-show-layer-is-separate-from-main ()
  (let ((rows (append '((:id "ui.show-end" :ko "쇼 마침" :mode view :keys (:show "<escape>"))
                        (:id "ui.deselect" :ko "선택 해제" :mode edit :keys (:office "<escape>")))
                      ocm-test--valid)))
    (should (null (ocm-test--problems rows)))))

(ert-deftest ocm-show-layer-clash-is-reported ()
  (let ((rows (append '((:id "ui.show-end" :ko "쇼 마침" :mode view :keys (:show "q"))
                        (:id "ui.show-quit" :ko "끝내기" :mode view :keys (:show "q")))
                      ocm-test--valid)))
    (should (member '(key-clash show "q" ("ui.show-end" "ui.show-quit"))
                    (ocm-test--problems rows)))))

(ert-deftest ocm-view-layer-binds-only-in-the-view-keymap ()
  "A :view key of a both-mode row clashes with view keys, not with edit keys."
  (let ((view-clash (append '((:id "ui.a" :ko "가" :mode both :keys (:emacs "C-x C-0" :view "0"))
                              (:id "ui.b" :ko "나" :mode view :keys (:emacs "0")))
                            ocm-test--valid))
        (edit-ok (append '((:id "ui.a" :ko "가" :mode both :keys (:emacs "C-x C-0" :view "0"))
                           (:id "ui.b" :ko "나" :mode edit :keys (:emacs "0")))
                         ocm-test--valid)))
    (should (member '(key-clash main "0" ("ui.a" "ui.b")) (ocm-test--problems view-clash)))
    (should-not (cl-find 'key-clash (ocm-test--problems edit-ok) :key #'car))))

(ert-deftest ocm-unknown-key-layer-is-reported ()
  (let ((rows (cons '(:id "ui.z" :ko "제트" :mode both :keys (:vim "z"))
                    ocm-test--valid)))
    (should (member '(unknown-layer "ui.z" :vim) (ocm-test--problems rows)))))

(ert-deftest ocm-layer-accepts-a-list-of-keys ()
  (let ((ok (cons '(:id "ui.show-next" :ko "다음" :mode view :keys (:show ("SPC" "n" "<right>")))
                  ocm-test--valid))
        (clash (append '((:id "ui.show-next" :ko "다음" :mode view :keys (:show ("SPC" "n")))
                         (:id "ui.show-prev" :ko "이전" :mode view :keys (:show ("p" "n"))))
                       ocm-test--valid))
        (bad (cons '(:id "ui.show-x" :ko "엑스" :mode view :keys (:show ("SPC" "C-")))
                   ocm-test--valid)))
    (should (null (ocm-test--problems ok)))
    (should (member '(key-clash show "n" ("ui.show-next" "ui.show-prev"))
                    (ocm-test--problems clash)))
    (should (member '(bad-key "ui.show-x" "C-") (ocm-test--problems bad)))))

(ert-deftest ocm-view-and-edit-keymaps-are-separate ()
  (let ((ok (append '((:id "ui.prev-page" :ko "이전 쪽" :mode view :keys (:emacs "DEL"))
                      (:id "ui.backspace" :ko "앞 글자 지우기" :mode edit :keys (:emacs "DEL")))
                    ocm-test--valid))
        (clash (append '((:id "ui.prev-page" :ko "이전 쪽" :mode view :keys (:emacs "DEL"))
                         (:id "ui.zoom-out" :ko "축소" :mode both :keys (:emacs "DEL")))
                       ocm-test--valid)))
    (should (null (ocm-test--problems ok)))
    (should (member '(key-clash main "DEL" ("ui.prev-page" "ui.zoom-out"))
                    (ocm-test--problems clash)))))

(ert-deftest ocm-row-without-mode-counts-in-both-keymaps ()
  (let ((rows (append '((:id "ui.prev-page" :ko "이전 쪽" :mode view :keys (:emacs "DEL"))
                        (:id "ui.erase" :ko "지우기" :keys (:emacs "DEL")))
                      ocm-test--valid)))
    (should (member '(key-clash main "DEL" ("ui.erase" "ui.prev-page"))
                    (ocm-test--problems rows)))))

(ert-deftest ocm-hidden-row-with-surface-is-reported ()
  (dolist (surface '((:keys (:emacs "C-c C-d")) (:evil (:normal "g d"))
                     (:context (text)) (:embark (text-range)) (:strip t)
                     (:menu ("Debug"))))
    (let ((rows (cons (append '(:id "debug.dump" :hidden "engine diagnostics") surface)
                      (seq-remove (lambda (r) (equal (plist-get r :id) "debug.dump"))
                                  ocm-test--valid))))
      (should (member '(hidden-with-surface "debug.dump") (ocm-test--problems rows))))))

(ert-deftest ocm-empty-bindings-are-not-reachable ()
  (dolist (row '((:id "ui.lonely" :ko "외톨이" :mode both :keys (:emacs nil))
                 (:id "ui.lonely" :ko "외톨이" :mode both :evil (:normal nil))
                 (:id "ui.lonely" :ko "외톨이" :mode both :keys (:show ()))))
    (should (member '(unreachable "ui.lonely")
                    (ocm-test--problems (cons row ocm-test--valid))))))

(ert-deftest ocm-unknown-evil-state-is-reported ()
  (let ((bad (cons '(:id "ui.e" :ko "이" :mode both :evil (:nomral "g e"))
                   ocm-test--valid))
        (ok (cons '(:id "ui.e" :ko "이" :mode both
                    :evil (:normal "g e" :visual "g e" :motion "g e" :insert "C-c C-e"
                           :emacs "C-c C-e" :operator "g e" :replace "C-c C-e"))
                  ocm-test--valid)))
    (should (member '(unknown-layer "ui.e" :nomral) (ocm-test--problems bad)))
    (should (null (ocm-test--problems ok)))))

(ert-deftest ocm-row-binding-a-key-twice-does-not-clash-with-itself ()
  (let ((rows (cons '(:id "ui.find" :ko "찾기" :mode both
                      :keys (:emacs "C-c C-f" :office "C-c C-f" :show ("n" "n")))
                    ocm-test--valid)))
    (should (null (ocm-test--problems rows)))))

(defconst ocm-test--mutating-engine
  '((source . "fixture") (rev . "0")
    (commands . [((id . "edit.cut") (label . "Cut") (menu . ["Home"]) (mutates . t))
                 ((id . "view.zoom") (label . "Zoom") (menu . ["View"]) (mutates . nil))])))

(ert-deftest ocm-mutating-engine-row-without-mode-defaults-to-edit ()
  (let ((edit-only '((:id "edit.cut" :ko "잘라내기" :keys (:emacs "DEL"))
                     (:id "view.zoom" :ko "확대/축소" :mode both)
                     (:id "ui.prev-page" :ko "이전 쪽" :mode view :keys (:emacs "DEL"))))
        (both '((:id "edit.cut" :ko "잘라내기" :mode both)
                (:id "view.zoom" :ko "확대/축소" :keys (:emacs "DEL"))
                (:id "ui.prev-page" :ko "이전 쪽" :mode view :keys (:emacs "DEL")))))
    (should (null (office-reader-command-map-problems
                   edit-only ocm-test--mutating-engine nil nil)))
    (should (member '(key-clash main "DEL" ("ui.prev-page" "view.zoom"))
                    (office-reader-command-map-problems
                     both ocm-test--mutating-engine nil nil)))))

(ert-deftest ocm-format-only-layers-are-enforced ()
  (let ((rows (append '((:id "ui.h" :ko "한" :mode both :keys (:hancom "M-l"))
                        (:id "ui.s" :ko "쇼" :mode view :keys (:show "q")))
                      ocm-test--valid)))
    (let ((word (office-reader-command-map-problems
                 rows ocm-test--engine (car ocm-test--targets) (cadr ocm-test--targets)
                 'word))
          (hwp (office-reader-command-map-problems
                rows ocm-test--engine (car ocm-test--targets) (cadr ocm-test--targets)
                'hwp))
          (deck (office-reader-command-map-problems
                 rows ocm-test--engine (car ocm-test--targets) (cadr ocm-test--targets)
                 'deck)))
      (should (member '(layer-not-allowed "ui.h" :hancom) word))
      (should (member '(layer-not-allowed "ui.s" :show) word))
      (should (equal hwp '((layer-not-allowed "ui.s" :show))))
      (should (equal deck '((layer-not-allowed "ui.h" :hancom)))))))

(ert-deftest ocm-user-reserved-key-is-reported ()
  (dolist (key '("C-c m" "C-c M" "C-c m x"))
    (let ((rows (cons `(:id "ui.r" :ko "리본" :mode both :keys (:emacs ,key))
                      ocm-test--valid)))
      (should (member `(reserved-key "ui.r" ,key) (ocm-test--problems rows)))))
  (dolist (key '("C-c C-m" "C-c ." "C-c 1" "C-c <f5>"))
    (let ((rows (cons `(:id "ui.r" :ko "리본" :mode both :keys (:emacs ,key))
                      ocm-test--valid)))
      (should (null (ocm-test--problems rows))))))

(ert-deftest ocm-read-engine-rejects-non-vector-menu ()
  (let* ((root (file-name-as-directory (make-temp-file "ocm" t)))
         (office-reader-command-map-root root))
    (unwind-protect
        (progn
          (make-directory (expand-file-name "engines" root))
          (with-temp-file (expand-file-name "engines/x.json" root)
            (insert "{\"source\":\"s\",\"rev\":\"r\",\"commands\":[{\"id\":\"a\",\"label\":\"A\",\"menu\":\"Home\"}]}"))
          (should-error (office-reader-command-map--read-engine 'x))
          (with-temp-file (expand-file-name "engines/x.json" root)
            (insert "{\"source\":\"s\",\"rev\":\"r\",\"commands\":[{\"id\":\"a\",\"label\":\"A\",\"menu\":[\"Home\"]}]}"))
          (should (office-reader-command-map--read-engine 'x)))
      (delete-directory root t))))

;;; Real maps: every format must validate cleanly.

(dolist (format office-reader-command-map-formats)
  (eval
   `(ert-deftest ,(intern (format "ocm-real-map-%s-is-valid" format)) ()
      (should (equal nil (office-reader-command-map-validate ',format))))))

(provide 'office-reader-command-map-test)
(ert-deftest ocm-readme-view-keys-are-bound-in-every-paged-format ()
  "The view keys README.org lists for paged documents work in HWP, DOCX and PDF."
  (require 'office-reader-commands)
  (dolist (format '(hwp word pdf))
    (let ((view (plist-get (office-reader-commands-build format) :view)))
      (dolist (key '("n" "p" "SPC" "DEL" "<" ">" "G" "j" "k" "h" "l" "=" "-" "0" "W" "H"
                     "r" "R" "t" "d" "P" "o" "T" "s" "M-n" "M-p" "i" "g" "q"))
        (unless (commandp (keymap-lookup view key))
          (ert-fail (list format key 'unbound)))))))

;;; office-reader-command-map-test.el ends here
