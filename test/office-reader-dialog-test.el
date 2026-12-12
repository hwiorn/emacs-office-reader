;;; office-reader-dialog-test.el --- Parameter form tests  -*- lexical-binding: t; -*-

;;; Commentary:

;; The widget form built from a parameter schema: fields, values, OK,
;; Cancel and the apply-and-undo preview.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'office-reader-dialog)

(defmacro office-reader-dialog-test--with-form (spec &rest body)
  "Open a form with SPEC (arguments of `office-reader-dialog-open') and run BODY.
`form' is the form buffer and `source' the document buffer."
  (declare (indent 1))
  `(let ((source (generate-new-buffer " *dialog-source*")))
     (unwind-protect
         (with-current-buffer source
           (let ((form (apply #'office-reader-dialog-open ,spec)))
             (unwind-protect (progn ,@body)
               (when (buffer-live-p form) (kill-buffer form)))))
       (kill-buffer source))))

(defconst office-reader-dialog-test--schema
  (office-reader-params-parse
   "{text: string, size?: pt, bold?: bool, align?: left|center|right, on: bool}"))

(ert-deftest office-reader-dialog-test-ok-hands-over-the-typed-values ()
  (let (received where)
    (office-reader-dialog-test--with-form
        (list "Font" office-reader-dialog-test--schema
              :on-ok (lambda (params) (setq received params where (current-buffer))))
      (office-reader-dialog-set form "text" "Hello")
      (office-reader-dialog-set form "size" "12.5")
      (office-reader-dialog-set form "bold" "true")
      (office-reader-dialog-set form "align" "center")
      (office-reader-dialog-set form "on" "true")
      (office-reader-dialog-ok form)
      (should (equal received '(:text "Hello" :size 12.5 :bold t :align "center" :on t)))
      (should (eq where source))
      (should-not (buffer-live-p form)))))

(ert-deftest office-reader-dialog-test-unset-optional-fields-are-left-out ()
  (office-reader-dialog-test--with-form
      (list "Font" office-reader-dialog-test--schema :on-ok #'ignore)
    (office-reader-dialog-set form "text" "x")
    (should (equal (office-reader-dialog-params form) '(:text "x" :on :false)))))

(ert-deftest office-reader-dialog-test-a-missing-required-value-keeps-the-form-open ()
  (let (called)
    (office-reader-dialog-test--with-form
        (list "Font" office-reader-dialog-test--schema :on-ok (lambda (_) (setq called t)))
      (should-error (office-reader-dialog-ok form) :type 'user-error)
      (should (buffer-live-p form))
      (should-not called)
      (with-current-buffer form
        (should (string-match-p "text is required" (buffer-string)))))))

(ert-deftest office-reader-dialog-test-defaults-seed-the-fields ()
  (office-reader-dialog-test--with-form
      (list "Font" office-reader-dialog-test--schema :on-ok #'ignore
            :defaults '(:text "seed" :bold t :size 10))
    (should (equal (office-reader-dialog-params form)
                   '(:text "seed" :size 10 :bold t :on :false)))))

(ert-deftest office-reader-dialog-test-a-one-of-group-needs-a-member ()
  (office-reader-dialog-test--with-form
      (list "Insert" (office-reader-params-parse "{path? | data: base64}") :on-ok #'ignore)
    (should-error (office-reader-dialog-params form) :type 'user-error)
    (office-reader-dialog-set form "data" "QUJD")
    (should (equal (office-reader-dialog-params form) '(:data "QUJD")))))

(ert-deftest office-reader-dialog-test-preview-applies-and-takes-back ()
  (let (log)
    (office-reader-dialog-test--with-form
        (list "Font" (office-reader-params-parse "{size: pt}")
              :on-ok (lambda (params) (push (list 'ok params) log))
              :preview (list :apply (lambda (params) (push (list 'apply params) log))
                             :undo (lambda () (push 'undo log))))
      (office-reader-dialog-set form "size" "10")
      (with-current-buffer form (office-reader-dialog-preview))
      (office-reader-dialog-set form "size" "14")
      (with-current-buffer form (office-reader-dialog-preview))
      (office-reader-dialog-ok form)
      (should (equal (reverse log)
                     '((apply (:size 10)) undo (apply (:size 14)) undo (ok (:size 14))))))))

(ert-deftest office-reader-dialog-test-cancel-takes-the-preview-back ()
  (let (log)
    (office-reader-dialog-test--with-form
        (list "Font" (office-reader-params-parse "{size: pt}") :on-ok #'ignore
              :preview (list :apply (lambda (params) (push (list 'apply params) log))
                             :undo (lambda () (push 'undo log))))
      (office-reader-dialog-set form "size" "10")
      (with-current-buffer form (office-reader-dialog-preview))
      (office-reader-dialog-cancel form)
      (should (equal (reverse log) '((apply (:size 10)) undo)))
      (should-not (buffer-live-p form)))))

(ert-deftest office-reader-dialog-test-a-failing-preview-shows-the-error ()
  (office-reader-dialog-test--with-form
      (list "Font" (office-reader-params-parse "{size: pt}") :on-ok #'ignore
            :preview (list :apply (lambda (_) (user-error "size out of range"))
                           :undo #'ignore))
    (office-reader-dialog-set form "size" "10")
    (with-current-buffer form
      (office-reader-dialog-preview)
      (should (string-match-p "size out of range" (buffer-string))))))

(provide 'office-reader-dialog-test)
;;; office-reader-dialog-test.el ends here
