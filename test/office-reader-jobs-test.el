;;; office-reader-jobs-test.el --- Tests for background jobs  -*- lexical-binding: t; -*-

;;; Commentary:

;; The job manager needs no dynamic module: module jobs are checked through a
;; fake module (the four `job-*' functions every module defines), subprocess
;; jobs through a real child Emacs.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'office-reader-jobs)

(defmacro orj-test--clean (&rest body)
  "Run BODY with an empty job table, restoring what it touched."
  (declare (indent 0))
  `(let ((office-reader-jobs--all nil)
         (office-reader-jobs--native (make-hash-table :test #'equal))
         (office-reader-jobs--channels nil)
         (office-reader-jobs--spinner-timer nil)
         (office-reader-jobs-notify nil))
     (unwind-protect (progn ,@body)
       (when office-reader-jobs--spinner-timer
         (cancel-timer office-reader-jobs--spinner-timer)))))

(defun orj-test--wait (job)
  "Wait for JOB, failing the test if it hangs."
  (should (memq (office-reader-jobs-wait job 20) '(done failed cancelled))))

(ert-deftest orj-a-job-calls-its-callback-with-the-result ()
  (orj-test--clean
    (let (seen)
      (let ((job (office-reader-jobs-run
                  "demo" (lambda (job) (office-reader-jobs-succeed job 42))
                  :callback (lambda (result) (setq seen result)))))
        (should (eq (office-reader-job-state job) 'done))
        (should (equal seen 42))
        (should (= (office-reader-job-progress job) 1.0))))))

(ert-deftest orj-an-error-in-start-fails-the-job-through-the-errback ()
  (orj-test--clean
    (let (message-seen)
      (let ((job (office-reader-jobs-run
                  "demo" (lambda (_job) (error "no space left"))
                  :errback (lambda (message _job) (setq message-seen message)))))
        (should (eq (office-reader-job-state job) 'failed))
        (should (equal message-seen "no space left"))
        (should (equal (office-reader-job-error job) "no space left"))))))

(ert-deftest orj-jobs-with-one-key-run-one-at-a-time-in-order ()
  (orj-test--clean
    (let (order jobs)
      (dotimes (i 3)
        (let ((n i))
          (push (office-reader-jobs-run
                 (format "save %d" n)
                 (lambda (_job) (push (list 'start n) order))
                 :key "/tmp/doc.docx")
                jobs)))
      (setq jobs (nreverse jobs))
      (should (equal (reverse order) '((start 0))))
      (should (equal (mapcar #'office-reader-job-state jobs) '(running queued queued)))
      (office-reader-jobs-succeed (nth 0 jobs))
      (should (equal (reverse order) '((start 0) (start 1))))
      (office-reader-jobs-succeed (nth 1 jobs))
      (office-reader-jobs-succeed (nth 2 jobs))
      (should (equal (reverse order) '((start 0) (start 1) (start 2))))
      (should (equal (mapcar #'office-reader-job-state jobs) '(done done done))))))

(ert-deftest orj-jobs-with-different-keys-run-together ()
  (orj-test--clean
    (let ((a (office-reader-jobs-run "a" #'ignore :key "a"))
          (b (office-reader-jobs-run "b" #'ignore :key "b")))
      (should (eq (office-reader-job-state a) 'running))
      (should (eq (office-reader-job-state b) 'running)))))

(ert-deftest orj-a-queued-job-can-be-cancelled-and-never-starts ()
  (orj-test--clean
    (let* ((started nil)
           (first (office-reader-jobs-run "first" #'ignore :key "k"))
           (second (office-reader-jobs-run "second" (lambda (_) (setq started t)) :key "k")))
      (office-reader-jobs-cancel second)
      (should (eq (office-reader-job-state second) 'cancelled))
      (office-reader-jobs-succeed first)
      (should-not started))))

(ert-deftest orj-a-job-without-a-cancel-function-says-so ()
  (orj-test--clean
    (let ((job (office-reader-jobs-run "plain" #'ignore)))
      (should-error (office-reader-jobs-cancel job) :type 'user-error)
      (should (eq (office-reader-job-state job) 'running)))))

(ert-deftest orj-the-mode-line-shows-progress-while-the-job-runs ()
  (orj-test--clean
    (with-temp-buffer
      (let ((job (office-reader-jobs-run "Save a.docx" #'ignore :buffer (current-buffer))))
        (office-reader-jobs-progress job 0.43 "encode")
        (should (string-match-p "Save a\\.docx.*43%" office-reader-jobs--indicator))
        (office-reader-jobs-succeed job)
        (should-not office-reader-jobs--indicator)))))

(ert-deftest orj-the-list-shows-the-jobs-and-cancels-one ()
  (orj-test--clean
    (let ((cancelled nil))
      (with-temp-buffer
        (let ((job (office-reader-jobs-run
                    "Save a.docx"
                    (lambda (job)
                      (setf (office-reader-job-cancel-fn job)
                            (lambda (job) (setq cancelled t) (office-reader-jobs-cancelled job))))
                    :buffer (current-buffer) :file "/tmp/a.docx")))
          (unwind-protect
              (progn
                (save-window-excursion
                  (office-reader-jobs-list)
                  (should (derived-mode-p 'office-reader-jobs-list-mode))
                  (goto-char (point-min))
                  (should (search-forward "Save a.docx" nil t))
                  (should (search-forward "running" nil t))
                  (goto-char (point-min))
                  (office-reader-jobs-list-cancel)
                  (should cancelled)
                  (should (eq (office-reader-job-state job) 'cancelled))))
            (kill-buffer "*Office Reader Jobs*")))))))

(ert-deftest orj-killing-emacs-asks-while-a-job-runs ()
  (orj-test--clean
    (should (office-reader-jobs--query-kill-emacs))
    (let ((job (office-reader-jobs-run "Save a.docx" #'ignore))
          asked)
      (cl-letf (((symbol-function 'yes-or-no-p)
                 (lambda (prompt) (setq asked prompt) nil)))
        (should-not (run-hook-with-args-until-failure 'kill-emacs-query-functions)))
      (should (string-match-p "1 office-reader background job is still running" asked))
      (should (string-match-p "Save a\\.docx" asked))
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) t)))
        (should (run-hook-with-args-until-failure 'kill-emacs-query-functions)))
      (office-reader-jobs-succeed job)
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) (error "must not ask"))))
        (should (run-hook-with-args-until-failure 'kill-emacs-query-functions))))))

(ert-deftest orj-killing-a-buffer-asks-and-cancels-its-job ()
  (orj-test--clean
    (let* ((buffer (generate-new-buffer "orj-doc"))
           (cancelled nil))
      (with-current-buffer buffer
        (office-reader-jobs-run
         "Save a.docx"
         (lambda (job)
           (setf (office-reader-job-cancel-fn job)
                 (lambda (job) (setq cancelled t) (office-reader-jobs-cancelled job))))
         :buffer buffer))
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) nil)))
        (should-not (kill-buffer buffer)))
      (should (buffer-live-p buffer))
      (should-not cancelled)
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) t)))
        (should (kill-buffer buffer)))
      (should cancelled))))

;;;; Module jobs through a fake module

(defmacro orj-test--with-fake-module (status-var &rest body)
  "Run BODY with a module `fake' whose jobs report the alist in STATUS-VAR."
  (declare (indent 1))
  `(let ((channel nil) (forgotten nil) (cancelled nil))
     (cl-letf (((symbol-function 'office-reader-fake-dyn-job-channel)
                (lambda (process) (setq channel process)))
               ((symbol-function 'office-reader-fake-dyn-job-status)
                (lambda (id) (alist-get id ,status-var)))
               ((symbol-function 'office-reader-fake-dyn-job-forget)
                (lambda (id) (push id forgotten)))
               ((symbol-function 'office-reader-fake-dyn-job-cancel)
                (lambda (id) (push id cancelled) t)))
       (unwind-protect (progn ,@body)
         (when-let* ((entry (assq 'fake office-reader-jobs--channels)))
           (delete-process (cdr entry)))))))

(defun orj-test--send (event)
  "Deliver the text EVENT as the fake module's pipe would."
  (let ((process (cdr (assq 'fake office-reader-jobs--channels))))
    (funcall (process-filter process) process event)))

(ert-deftest orj-module-events-drive-progress-and-completion-without-polling ()
  (orj-test--clean
    (let ((status (list (cons 7 (list 'running 0.0 "" nil))))
          (committed nil) (result nil))
      (orj-test--with-fake-module status
        (let ((job (office-reader-jobs-run
                    "Save a.docx"
                    (lambda (job)
                      (office-reader-jobs-attach job 'fake 7 (lambda (_) (setq committed t))))
                    :callback (lambda (r) (setq result (list 'called r))))))
          (should (eq (office-reader-job-state job) 'running))
          ;; An event split across two reads still counts once.
          (orj-test--send "P\t7\t0.4")
          (orj-test--send "00\tencode\n")
          (should (= (office-reader-job-progress job) 0.4))
          (should (equal (office-reader-job-label job) "encode"))
          (setf (alist-get 7 status) (list 'done 1.0 "write" nil))
          (orj-test--send "D\t7\tdone\n")
          (should committed)
          (should (eq (office-reader-job-state job) 'done))
          (should (equal result '(called nil))))))))

(ert-deftest orj-a-failed-module-job-fails-with-the-modules-message ()
  (orj-test--clean
    (let ((status (list (cons 3 (list 'failed 0.2 "write" "doc.docx: write failed: disk full"))))
          message-seen)
      (orj-test--with-fake-module status
        (let ((job (office-reader-jobs-run
                    "Save doc.docx"
                    (lambda (job) (office-reader-jobs-attach job 'fake 3))
                    :errback (lambda (message _job) (setq message-seen message)))))
          (orj-test--send "D\t3\tfailed\n")
          (should (eq (office-reader-job-state job) 'failed))
          (should (equal message-seen "doc.docx: write failed: disk full"))
          (should (member 3 forgotten)))))))

(ert-deftest orj-a-module-job-that-ended-before-attach-is-settled-from-its-status ()
  (orj-test--clean
    (let ((status (list (cons 5 (list 'done 1.0 "write" nil)))) (committed nil))
      (orj-test--with-fake-module status
        (let ((job (office-reader-jobs-run
                    "Save a.docx"
                    (lambda (job)
                      (office-reader-jobs-attach job 'fake 5 (lambda (_) (setq committed t)))))))
          (orj-test--wait job)
          (should committed)
          (should (eq (office-reader-job-state job) 'done)))))))

(ert-deftest orj-a-failing-commit-fails-the-job ()
  (orj-test--clean
    (let ((status (list (cons 9 (list 'done 1.0 "" nil)))) message-seen)
      (orj-test--with-fake-module status
        (let ((job (office-reader-jobs-run
                    "Save a.docx"
                    (lambda (job)
                      (office-reader-jobs-attach job 'fake 9 (lambda (_) (error "the document is closed"))))
                    :errback (lambda (message _) (setq message-seen message)))))
          (orj-test--wait job)
          (should (eq (office-reader-job-state job) 'failed))
          (should (equal message-seen "the document is closed")))))))

(ert-deftest orj-cancelling-a-module-job-asks-the-module ()
  (orj-test--clean
    (let ((status (list (cons 4 (list 'running 0.1 "encode" nil)))))
      (orj-test--with-fake-module status
        (let ((job (office-reader-jobs-run
                    "Save a.docx" (lambda (job) (office-reader-jobs-attach job 'fake 4)))))
          (office-reader-jobs-cancel job)
          (should (equal cancelled '(4)))
          (setf (alist-get 4 status) (list 'cancelled 0.1 "encode" nil))
          (orj-test--send "D\t4\tcancelled\n")
          (should (eq (office-reader-job-state job) 'cancelled)))))))

;;;; Subprocess jobs

(ert-deftest orj-a-child-emacs-returns-its-value ()
  (orj-test--clean
    (let* (result
           (job (office-reader-jobs-run
                 "child" (lambda (job) (office-reader-jobs-run-emacs job '(list (+ 1 2) "ok")))
                 :callback (lambda (r) (setq result r)))))
      (orj-test--wait job)
      (should (eq (office-reader-job-state job) 'done))
      (should (equal result '(3 "ok"))))))

(ert-deftest orj-a-child-emacs-error-fails-the-job-with-its-message ()
  (orj-test--clean
    (let* (message-seen
           (job (office-reader-jobs-run
                 "child" (lambda (job) (office-reader-jobs-run-emacs job '(error "template is broken")))
                 :errback (lambda (message _) (setq message-seen message)))))
      (orj-test--wait job)
      (should (eq (office-reader-job-state job) 'failed))
      (should (equal message-seen "template is broken")))))

(ert-deftest orj-cancelling-a-child-emacs-job-kills-the-child ()
  (orj-test--clean
    (let* ((job (office-reader-jobs-run
                 "child" (lambda (job) (office-reader-jobs-run-emacs job '(progn (sleep-for 30) 1))))))
      (should (eq (office-reader-job-state job) 'running))
      (office-reader-jobs-cancel job)
      (orj-test--wait job)
      (should (eq (office-reader-job-state job) 'cancelled)))))

(ert-deftest orj-emacs-keeps-running-timers-while-a-child-job-works ()
  (orj-test--clean
    (let* ((ticks 0)
           (timer (run-with-timer 0 0.02 (lambda () (cl-incf ticks))))
           (job (office-reader-jobs-run
                 "child" (lambda (job) (office-reader-jobs-run-emacs job '(progn (sleep-for 0.6) 1))))))
      (unwind-protect
          (progn
            (orj-test--wait job)
            (should (> ticks 5)))
        (cancel-timer timer)))))

(ert-deftest orj-an-error-in-callback-is-reported-not-swallowed ()
  (orj-test--clean
    (let* ((err-got nil)
           (job-got nil)
           (job (office-reader-jobs-run
                 "cb-fail"
                 (lambda (job) (office-reader-jobs-succeed job 'ok))
                 :callback (lambda (_res) (error "callback boom"))
                 :errback (lambda (msg j) (setq err-got msg job-got j)))))
      (should (eq (office-reader-job-state job) 'failed))
      (should (equal err-got "callback boom"))
      (should (eq job-got job)))))

(ert-deftest orj-cancelling-a-queued-job-does-not-start-next-while-first-runs ()
  (orj-test--clean
    (let* ((started nil)
           (j1 (office-reader-jobs-run "j1" (lambda (_j) (push 'j1 started)) :key "k"))
           (j2 (office-reader-jobs-run "j2" (lambda (_j) (push 'j2 started)) :key "k"))
           (j3 (office-reader-jobs-run "j3" (lambda (_j) (push 'j3 started)) :key "k")))
      (should (eq (office-reader-job-state j1) 'running))
      (should (eq (office-reader-job-state j2) 'queued))
      (should (eq (office-reader-job-state j3) 'queued))
      (office-reader-jobs-cancel j2)
      (should (eq (office-reader-job-state j2) 'cancelled))
      (should (eq (office-reader-job-state j3) 'queued))
      (should (equal started '(j1)))
      (office-reader-jobs-succeed j1)
      (should (eq (office-reader-job-state j3) 'running))
      (should (equal started '(j3 j1))))))

(ert-deftest orj-github-token-is-never-forwarded-to-child-emacs ()
  (let ((office-reader-github-token "ghp_secret_test_token_123"))
    (let ((forms (office-reader-jobs--variable-forms)))
      (should-not (cl-some (lambda (form)
                             (or (eq (cadr form) 'office-reader-github-token)
                                 (string-match-p "ghp_secret_test_token_123" (prin1-to-string form))))
                           forms)))))

(provide 'office-reader-jobs-test)
;;; office-reader-jobs-test.el ends here
