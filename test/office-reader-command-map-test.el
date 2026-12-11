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

;;; Real maps: every format must validate cleanly.

(dolist (format office-reader-command-map-formats)
  (eval
   `(ert-deftest ,(intern (format "ocm-real-map-%s-is-valid" format)) ()
      (should (equal nil (office-reader-command-map-validate ',format))))))

(provide 'office-reader-command-map-test)
;;; office-reader-command-map-test.el ends here
