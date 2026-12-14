;;; office-reader-jobs.el --- Background jobs for saving, importing and exporting  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Saving, importing and exporting a large document can take seconds.  Those
;; operations run as jobs so Emacs stays responsive:
;;
;; - A module job runs on a worker thread of a Rust module.  The main thread
;;   takes a snapshot of the document and starts the job
;;   (`office-reader-jobs-attach'); the worker reports progress and completion
;;   through a pipe process (`Env::open_channel'), whose filter lands here, so
;;   nothing polls.  Only if a module cannot open the channel does a timer ask
;;   for the state.
;; - A subprocess job (`office-reader-jobs-run-emacs') evaluates a form in a
;;   child `emacs --batch' with the modules loaded and returns what it prints.
;;
;; `office-reader-jobs-run' is the entry point of all three: it names the job,
;; runs one job per key at a time (a second save of the same file waits for the
;; first), shows progress in the mode line of the document's buffer, lists the
;; jobs in `office-reader-jobs-list', and calls the callback or the errback
;; when the job ends.  Emacs asks before it is killed, or a buffer is killed,
;; while a job runs.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'tabulated-list)
(require 'json)

(defgroup office-reader-jobs nil
  "Background jobs of the office-reader package."
  :group 'office-reader
  :prefix "office-reader-jobs-")

(defcustom office-reader-jobs-notify 'message
  "How a finished or failed job tells you.
`message' prints it in the echo area; `desktop' also sends a desktop
notification (`notifications-notify') when Emacs has D-Bus; nil stays silent
about successes (failures are always reported)."
  :type '(choice (const :tag "Echo area" message)
                 (const :tag "Echo area and desktop notification" desktop)
                 (const :tag "Failures only" nil))
  :group 'office-reader-jobs)

(defcustom office-reader-jobs-spinner-interval 0.25
  "Seconds between spinner frames in the mode line while a job runs."
  :type 'number
  :group 'office-reader-jobs)

(defcustom office-reader-jobs-emacs-program
  (or (and invocation-directory invocation-name
           (expand-file-name invocation-name invocation-directory))
      "emacs")
  "Emacs program that runs subprocess jobs."
  :type 'file
  :group 'office-reader-jobs)

(defcustom office-reader-jobs-child-variables
  '("\\`office-reader-" "\\`org-export-" "\\`org-html-" "\\`org-odt-" "\\`lpr-" "\\`printer-name\\'")
  "Regexps of the customizable variables a child Emacs inherits.
A subprocess job starts with `-Q', so a variable you customized would be back
at its default there; those matching one of these regexps whose value differs
from the default and prints readably are set in the child before its work."
  :type '(repeat regexp)
  :group 'office-reader-jobs)

(defcustom office-reader-jobs-excluded-variables
  '("-\\(token\\|secret\\|password\\|api-key\\)\\'" "\\`office-reader-github-token\\'")
  "Regexps of variable names never forwarded to a child Emacs command line.
Credentials and secrets must not appear in `--eval' arguments visible to `ps'."
  :type '(repeat regexp)
  :group 'office-reader-jobs)

(cl-defstruct (office-reader-job (:constructor office-reader-job--make)
                                 (:copier nil))
  "One background job."
  id name key buffer file
  (state 'queued)                       ; queued running done failed cancelled
  (progress 0.0)
  label
  started finished
  start-fn callback errback on-progress
  cancel-fn commit-fn
  then                                  ; function of the job: next phase after a module job
  cleanup-fn                            ; function of no arguments, run when the job ends
  error result
  process                               ; child process of `office-reader-jobs-run-emacs'
  native)                               ; (FORMAT . ID) of a module job

(defvar office-reader-jobs--all nil
  "Every job not yet finished, plus the recently finished ones, newest first.")

(defvar office-reader-jobs--next-id 1
  "Number of the next job.")

(defvar office-reader-jobs--native (make-hash-table :test #'equal)
  "Running module jobs by (FORMAT . NATIVE-ID).")

(defvar office-reader-jobs--channels nil
  "Alist of (FORMAT . PIPE-PROCESS) of the modules whose events arrive by channel.")

(defvar office-reader-jobs--poll-timer nil
  "Timer asking modules without a channel for job state.")

(defvar office-reader-jobs--spinner-timer nil
  "Timer that advances the mode-line spinner while jobs run.")

(defvar office-reader-jobs--frame 0
  "Index of the spinner frame shown.")

(defconst office-reader-jobs--frames ["|" "/" "-" "\\"]
  "Spinner frames of the mode line.")

(defconst office-reader-jobs--history 30
  "Finished jobs kept for `office-reader-jobs-list'.")

(defvar-local office-reader-jobs--indicator nil
  "Mode-line text of the jobs of this buffer, or nil.")
(put 'office-reader-jobs--indicator 'risky-local-variable t)

(add-to-list 'mode-line-misc-info
             '(office-reader-jobs--indicator (" " office-reader-jobs--indicator)))

;;;; Job table

(defun office-reader-jobs--running ()
  "Jobs that are queued or running."
  (cl-remove-if-not (lambda (job) (memq (office-reader-job-state job) '(queued running)))
                    office-reader-jobs--all))

(defun office-reader-jobs-buffer-jobs (&optional buffer)
  "Unfinished jobs belonging to BUFFER (default the current buffer)."
  (let ((buffer (or buffer (current-buffer))))
    (cl-remove-if-not (lambda (job) (eq (office-reader-job-buffer job) buffer))
                      (office-reader-jobs--running))))

(defun office-reader-jobs-busy-p (key)
  "Non-nil when a job with KEY is running or queued."
  (cl-some (lambda (job) (equal (office-reader-job-key job) key))
           (office-reader-jobs--running)))

(defun office-reader-jobs--trim ()
  "Forget finished jobs beyond the history."
  (let ((finished 0))
    (setq office-reader-jobs--all
          (cl-remove-if (lambda (job)
                          (and (not (memq (office-reader-job-state job) '(queued running)))
                               (> (cl-incf finished) office-reader-jobs--history)))
                        office-reader-jobs--all))))

;;;; Mode line and list

(defun office-reader-jobs--job-text (job)
  "One-line description of JOB for the mode line."
  (let ((frame (aref office-reader-jobs--frames
                     (mod office-reader-jobs--frame (length office-reader-jobs--frames)))))
    (if (eq (office-reader-job-state job) 'queued)
        (format "%s queued" (office-reader-job-name job))
      (format "%s %s %d%%" frame (office-reader-job-name job)
              (round (* 100 (office-reader-job-progress job)))))))

(defun office-reader-jobs--refresh-indicators ()
  "Set each buffer's mode-line text from its unfinished jobs."
  (let ((seen nil))
    (dolist (job (office-reader-jobs--running))
      (let ((buffer (office-reader-job-buffer job)))
        (when (and (buffer-live-p buffer) (not (memq buffer seen)))
          (push buffer seen)
          (with-current-buffer buffer
            (setq office-reader-jobs--indicator
                  (propertize (office-reader-jobs--job-text job)
                              'help-echo "Background job: mouse-1 lists jobs"
                              'mouse-face 'mode-line-highlight
                              'local-map (let ((map (make-sparse-keymap)))
                                           (define-key map [mode-line mouse-1]
                                                       #'office-reader-jobs-list)
                                           map)))
            (force-mode-line-update)))))
    (dolist (buffer (buffer-list))
      (when (and (not (memq buffer seen))
                 (buffer-local-value 'office-reader-jobs--indicator buffer))
        (with-current-buffer buffer
          (setq office-reader-jobs--indicator nil)
          (force-mode-line-update))))))

(defun office-reader-jobs--tick ()
  "Advance the spinner."
  (cl-incf office-reader-jobs--frame)
  (office-reader-jobs--changed))

(defun office-reader-jobs--ensure-spinner ()
  "Run the spinner timer exactly while jobs run."
  (cond ((and (office-reader-jobs--running) (not office-reader-jobs--spinner-timer))
         (setq office-reader-jobs--spinner-timer
               (run-with-timer office-reader-jobs-spinner-interval
                               office-reader-jobs-spinner-interval
                               #'office-reader-jobs--tick)))
        ((and (not (office-reader-jobs--running)) office-reader-jobs--spinner-timer)
         (cancel-timer office-reader-jobs--spinner-timer)
         (setq office-reader-jobs--spinner-timer nil))))

(defun office-reader-jobs--changed ()
  "Redraw everything that shows job state."
  (office-reader-jobs--refresh-indicators)
  (let ((list (get-buffer "*Office Reader Jobs*")))
    (when (buffer-live-p list)
      (with-current-buffer list
        (revert-buffer nil t)))))

(defun office-reader-jobs--elapsed (job)
  "Seconds JOB has run, or took."
  (- (or (office-reader-job-finished job) (float-time))
     (or (office-reader-job-started job) (float-time))))

(defun office-reader-jobs--list-entries ()
  "Rows of the jobs list."
  (mapcar
   (lambda (job)
     (list job
           (vector (office-reader-job-name job)
                   (or (and (office-reader-job-file job)
                            (abbreviate-file-name (office-reader-job-file job)))
                       "")
                   (symbol-name (office-reader-job-state job))
                   (format "%3d%%%s" (round (* 100 (office-reader-job-progress job)))
                           (if (office-reader-job-label job)
                               (concat " " (office-reader-job-label job))
                             ""))
                   (format "%.1fs" (office-reader-jobs--elapsed job)))))
   (reverse office-reader-jobs--all)))

(defvar-keymap office-reader-jobs-list-mode-map
  :doc "Keymap of `office-reader-jobs-list-mode'."
  :parent tabulated-list-mode-map
  "c" #'office-reader-jobs-list-cancel
  "k" #'office-reader-jobs-list-cancel
  "RET" #'office-reader-jobs-list-visit)

(define-derived-mode office-reader-jobs-list-mode tabulated-list-mode "Office Jobs"
  "Major mode listing the background jobs of office-reader."
  (setq tabulated-list-format [("Job" 28 t) ("Document" 36 t) ("State" 10 t)
                               ("Progress" 24 nil) ("Elapsed" 8 nil)]
        tabulated-list-entries #'office-reader-jobs--list-entries
        tabulated-list-padding 1)
  (tabulated-list-init-header))

(defun office-reader-jobs-list ()
  "Show the background jobs: what runs, how far, and for how long."
  (interactive)
  (let ((buffer (get-buffer-create "*Office Reader Jobs*")))
    (with-current-buffer buffer
      (unless (derived-mode-p 'office-reader-jobs-list-mode)
        (office-reader-jobs-list-mode))
      (tabulated-list-print t))
    (pop-to-buffer buffer)))

(defun office-reader-jobs-list-cancel ()
  "Cancel the job on the current line."
  (interactive)
  (let ((job (tabulated-list-get-id)))
    (unless job (user-error "No job on this line"))
    (office-reader-jobs-cancel job)))

(defun office-reader-jobs-list-visit ()
  "Show the document of the job on the current line."
  (interactive)
  (let ((buffer (and (tabulated-list-get-id)
                     (office-reader-job-buffer (tabulated-list-get-id)))))
    (if (buffer-live-p buffer)
        (pop-to-buffer buffer)
      (user-error "The document is gone"))))

;;;; Running a job

(defun office-reader-jobs-run (name start &rest keys)
  "Run the job NAME: call START, a function of the job, when its turn comes.
START begins the work and returns; the work ends the job by calling
`office-reader-jobs-succeed', `office-reader-jobs-fail' or
`office-reader-jobs-cancelled' (a module job through
`office-reader-jobs-attach', a subprocess through
`office-reader-jobs-run-emacs').  An error START signals fails the job.

KEYS:
 :key       jobs with the same key run one at a time, first come first served
 :buffer    the document's buffer (default the current one): its mode line
            shows the progress, callbacks run in it, killing it asks first
 :file      the file the job writes, shown in the list
 :callback  function of the result, called when the job succeeds
 :errback   function of the message and the job, called when it fails
 :on-progress function of the job, called when its progress changes
Return the job."
  (let ((job (office-reader-job--make
              :id (prog1 office-reader-jobs--next-id (cl-incf office-reader-jobs--next-id))
              :name name :start-fn start
              :key (plist-get keys :key)
              :buffer (or (plist-get keys :buffer) (current-buffer))
              :file (plist-get keys :file)
              :callback (plist-get keys :callback)
              :errback (plist-get keys :errback)
              :on-progress (plist-get keys :on-progress)
              :cleanup-fn (plist-get keys :cleanup))))
    (push job office-reader-jobs--all)
    (unless (and (office-reader-job-key job)
                 (cl-some (lambda (other)
                            (and (not (eq other job))
                                 (equal (office-reader-job-key other) (office-reader-job-key job))
                                 (memq (office-reader-job-state other) '(queued running))))
                          office-reader-jobs--all))
      (office-reader-jobs--start job))
    (office-reader-jobs--ensure-spinner)
    (office-reader-jobs--changed)
    job))

(defun office-reader-jobs--start (job)
  "Begin JOB: call its start function."
  (setf (office-reader-job-state job) 'running
        (office-reader-job-started job) (float-time))
  (condition-case err
      (with-current-buffer (if (buffer-live-p (office-reader-job-buffer job))
                               (office-reader-job-buffer job)
                             (current-buffer))
        (funcall (office-reader-job-start-fn job) job))
    (error (office-reader-jobs-fail job (error-message-string err)))))

(defun office-reader-jobs--next (job)
  "Start the oldest queued job that shares JOB's key."
  (when-let* ((key (office-reader-job-key job))
              (next (cl-find-if (lambda (other)
                                  (and (eq (office-reader-job-state other) 'queued)
                                       (equal (office-reader-job-key other) key)))
                                (reverse office-reader-jobs--all))))
    (office-reader-jobs--start next)))

(defun office-reader-jobs--finish (job state)
  "End JOB in STATE and start whatever waited for it."
  (let ((was-running (eq (office-reader-job-state job) 'running)))
    (when (memq (office-reader-job-state job) '(queued running))
      (setf (office-reader-job-state job) state
            (office-reader-job-finished job) (float-time))
      (when (eq state 'done)
        (setf (office-reader-job-progress job) 1.0))
      (when-let* ((native (office-reader-job-native job)))
        (remhash native office-reader-jobs--native))
      (when-let* ((cleanup (office-reader-job-cleanup-fn job)))
        (setf (office-reader-job-cleanup-fn job) nil)
        (with-demoted-errors "office-reader: job cleanup: %S"
          (funcall cleanup)))
      (office-reader-jobs--trim)
      (office-reader-jobs--ensure-spinner)
      (office-reader-jobs--changed)
      (when was-running
        (office-reader-jobs--next job))
      t)))

(defun office-reader-jobs--in-buffer (job fn &rest args)
  "Call FN with ARGS in JOB's buffer when it is alive, else where we are."
  (if (buffer-live-p (office-reader-job-buffer job))
      (with-current-buffer (office-reader-job-buffer job) (apply fn args))
    (apply fn args)))

(defun office-reader-jobs--announce (job text &optional failure)
  "Tell the user TEXT about JOB; FAILURE makes it a warning that always shows."
  (when (or failure office-reader-jobs-notify)
    (message "office-reader: %s" text)
    (when (and (eq office-reader-jobs-notify 'desktop)
               (fboundp 'notifications-notify)
               (featurep 'dbusbind)
               (not noninteractive))
      (ignore-errors
        (notifications-notify :title (if failure "Office Reader: failed" "Office Reader")
                              :body text
                              :urgency (if failure 'critical 'low)))))
  job)

(defun office-reader-jobs-succeed (job &optional result)
  "End JOB successfully with RESULT and call its callback."
  (when (eq (office-reader-job-state job) 'running)
    (let ((commit (office-reader-job-commit-fn job))
          (committed nil))
      (condition-case err
          (progn
            (when commit
              (office-reader-jobs--in-buffer job commit job))
            (setf (office-reader-job-result job) result)
            (setq committed t)
            (office-reader-jobs--finish job 'done))
        (error (office-reader-jobs-fail job (error-message-string err))))
      (when committed
        (if (office-reader-job-callback job)
            (condition-case err
                (progn
                  (office-reader-jobs--in-buffer job (office-reader-job-callback job) result)
                  (office-reader-jobs--announce
                   job (format "%s finished (%.1fs)" (office-reader-job-name job)
                               (office-reader-jobs--elapsed job))))
              (error
               (let ((msg (error-message-string err)))
                 (setf (office-reader-job-state job) 'failed
                       (office-reader-job-error job) msg)
                 (office-reader-jobs--changed)
                 (office-reader-jobs--announce
                  job (format "%s failed: %s" (office-reader-job-name job) msg) t)
                 (when (office-reader-job-errback job)
                   (office-reader-jobs--in-buffer job (office-reader-job-errback job) msg job)))))
          (office-reader-jobs--announce
           job (format "%s finished (%.1fs)" (office-reader-job-name job)
                       (office-reader-jobs--elapsed job))))))))

(defun office-reader-jobs-fail (job message)
  "End JOB as failed with MESSAGE and call its errback."
  (when (office-reader-jobs--finish job 'failed)
    (setf (office-reader-job-error job) message)
    (office-reader-jobs--announce
     job (format "%s failed: %s" (office-reader-job-name job) message) t)
    (when (office-reader-job-errback job)
      (office-reader-jobs--in-buffer job (office-reader-job-errback job) message job))))

(defun office-reader-jobs-cancelled (job)
  "End JOB as cancelled."
  (when (office-reader-jobs--finish job 'cancelled)
    (office-reader-jobs--announce job (format "%s cancelled" (office-reader-job-name job)))))

(defun office-reader-jobs-progress (job fraction &optional label)
  "Record that JOB is FRACTION (0.0 to 1.0) done, doing LABEL."
  (setf (office-reader-job-progress job) (max 0.0 (min 1.0 fraction))
        (office-reader-job-label job) label)
  (when (office-reader-job-on-progress job)
    (funcall (office-reader-job-on-progress job) job))
  (office-reader-jobs--changed))

(defun office-reader-jobs-cancel (job)
  "Cancel JOB: a queued job never starts, a running one stops at its next check.
A job that cannot be cancelled reports so."
  (interactive (list (or (car (office-reader-jobs-buffer-jobs))
                         (user-error "No job is running in this buffer"))))
  (pcase (office-reader-job-state job)
    ('queued (office-reader-jobs-cancelled job))
    ('running
     (if (office-reader-job-cancel-fn job)
         (funcall (office-reader-job-cancel-fn job) job)
       (user-error "%s cannot be cancelled" (office-reader-job-name job))))
    (_ (user-error "%s has already ended" (office-reader-job-name job)))))

(defvar office-reader-jobs--current nil
  "Job currently executing its `start-fn' on the main thread, if any.")

(defun office-reader-jobs-drain-key (key &optional timeout)
  "Wait for every queued or running job sharing KEY to finish.
When the current job already owns KEY, return immediately instead of waiting
for jobs queued behind it."
  (when (and key
             (not (and office-reader-jobs--current
                       (equal (office-reader-job-key office-reader-jobs--current) key))))
    (let ((limit (+ (float-time) (or timeout 60)))
          job)
      (while (setq job (cl-find-if
                        (lambda (j)
                          (and (not (eq j office-reader-jobs--current))
                               (equal (office-reader-job-key j) key)
                               (memq (office-reader-job-state j) '(queued running))))
                        office-reader-jobs--all))
        (let ((rem (- limit (float-time))))
          (when (<= rem 0)
            (user-error "office-reader: timed out waiting for background job on %s" key))
          (office-reader-jobs-wait job rem))))))

(defun office-reader-jobs-wait (job &optional timeout)
  "Wait until JOB ends, up to TIMEOUT seconds; return its state.
Emacs keeps handling process output, timers and input meanwhile."
  (let ((deadline (and timeout (+ (float-time) timeout)))
        (dead-ticks 0))
    (while (and (memq (office-reader-job-state job) '(queued running))
                (or (null deadline) (< (float-time) deadline)))
      (let ((proc (office-reader-job-process job)))
        (when (and (processp proc) (process-live-p proc))
          (accept-process-output proc 0.015))
        (accept-process-output nil 0.005)
        (if (and (processp proc)
                 (not (process-live-p proc))
                 (memq (office-reader-job-state job) '(queued running)))
            (progn
              (while (accept-process-output proc 0.01))
              (accept-process-output nil 0.01)
              (setq dead-ticks (1+ dead-ticks))
              (when (and (>= dead-ticks 3)
                         (memq (office-reader-job-state job) '(queued running)))
                (let ((sentinel (process-sentinel proc)))
                  (when (functionp sentinel)
                    (funcall sentinel proc
                             (if (zerop (process-exit-status proc))
                                 "finished\n"
                               (format "exited abnormally with code %d\n"
                                       (process-exit-status proc))))))))
          (setq dead-ticks 0)))))
  (office-reader-job-state job))

;;;; Module jobs

(defun office-reader-jobs--fn (format suffix)
  "The module function `office-reader-FORMAT-dyn-SUFFIX'."
  (intern (format "office-reader-%s-dyn-%s" format suffix)))

(defun office-reader-jobs--channel-filter (format)
  "A process filter for FORMAT's events."
  (let ((pending ""))
    (lambda (_process output)
      (setq pending (concat pending output))
      (let (line)
        (while (string-match "\n" pending)
          (setq line (substring pending 0 (match-beginning 0))
                pending (substring pending (match-end 0)))
          (office-reader-jobs--event format (split-string line "\t")))))))

(defun office-reader-jobs--ensure-channel (format)
  "Open the event pipe of FORMAT's module; return non-nil when it is open."
  (let ((entry (assq format office-reader-jobs--channels)))
    (if (and entry (process-live-p (cdr entry)))
        t
      (condition-case nil
          (let ((process (make-pipe-process
                          :name (format "office-reader-%s-jobs" format)
                          :noquery t
                          :coding 'utf-8-unix
                          :filter (office-reader-jobs--channel-filter format))))
            (funcall (office-reader-jobs--fn format "job-channel") process)
            (setf (alist-get format office-reader-jobs--channels) process)
            t)
        (error nil)))))

(defun office-reader-jobs--event (format fields)
  "Handle the event FIELDS a FORMAT module sent."
  (when-let* ((job (gethash (cons format (string-to-number (nth 1 fields)))
                            office-reader-jobs--native)))
    (pcase (car fields)
      ("P" (office-reader-jobs-progress job (string-to-number (nth 2 fields)) (nth 3 fields)))
      ("D" (office-reader-jobs--native-ended job)))))

(defun office-reader-jobs--native-ended (job)
  "Settle the module job JOB, whose worker has finished."
  (let* ((format (car (office-reader-job-native job)))
         (id (cdr (office-reader-job-native job)))
         (status (funcall (office-reader-jobs--fn format "job-status") id))
         (state (car status)))
    (pcase state
      ('done (if (office-reader-job-then job)
                 (office-reader-jobs--advance job format id)
               (office-reader-jobs-succeed job)))
      ('cancelled
       (funcall (office-reader-jobs--fn format "job-forget") id)
       (office-reader-jobs-cancelled job))
      ('running nil)
      (_
       (funcall (office-reader-jobs--fn format "job-forget") id)
       (office-reader-jobs-fail job (or (nth 3 status) "the background job ended unexpectedly"))))))

(defun office-reader-jobs--advance (job format id)
  "Drop the finished module job ID of FORMAT and run JOB's next phase."
  (funcall (office-reader-jobs--fn format "job-forget") id)
  (remhash (office-reader-job-native job) office-reader-jobs--native)
  (let ((then (office-reader-job-then job)))
    (setf (office-reader-job-native job) nil
          (office-reader-job-then job) nil
          (office-reader-job-commit-fn job) nil
          (office-reader-job-cancel-fn job) nil)
    (office-reader-jobs-progress job 0.0 nil)
    (condition-case err
        (office-reader-jobs--in-buffer job then job)
      (error (office-reader-jobs-fail job (error-message-string err))))))

(defun office-reader-jobs--poll ()
  "Ask modules without a channel how their jobs stand."
  (let ((waiting nil))
    (maphash (lambda (native job)
               (unless (assq (car native) office-reader-jobs--channels)
                 (push job waiting)
                 (let ((status (funcall (office-reader-jobs--fn (car native) "job-status")
                                        (cdr native))))
                   (when status
                     (office-reader-jobs-progress job (nth 1 status) (nth 2 status))
                     (unless (eq (car status) 'running)
                       (office-reader-jobs--native-ended job))))))
             office-reader-jobs--native)
    (unless waiting
      (cancel-timer office-reader-jobs--poll-timer)
      (setq office-reader-jobs--poll-timer nil))))

(defun office-reader-jobs-attach (job format native-id &optional commit then)
  "Make JOB follow the module job NATIVE-ID of FORMAT's module.
The module reports progress and the end by channel (or, where the channel
cannot be opened, by a timer).  When the worker succeeded, COMMIT, a function
of JOB, runs in the job's buffer on this thread (collect the result there,
mark the document saved); an error it signals fails the job.  With THEN, a
function of JOB, the job does not end when the worker has: the module job is
dropped and THEN starts the next phase (which ends the job or attaches again)."
  (setf (office-reader-job-native job) (cons format native-id)
        (office-reader-job-commit-fn job) commit
        (office-reader-job-then job) then
        (office-reader-job-cancel-fn job)
        (lambda (job)
          (funcall (office-reader-jobs--fn format "job-cancel") native-id)
          job))
  (puthash (cons format native-id) job office-reader-jobs--native)
  (unless (office-reader-jobs--ensure-channel format)
    (unless office-reader-jobs--poll-timer
      (setq office-reader-jobs--poll-timer
            (run-with-timer 0.2 0.2 #'office-reader-jobs--poll))))
  ;; A short job can have ended before the channel was open.
  (let ((status (funcall (office-reader-jobs--fn format "job-status") native-id)))
    (when (and status (not (eq (car status) 'running)))
      (run-at-time 0 nil (lambda ()
                           (when (gethash (cons format native-id) office-reader-jobs--native)
                             (office-reader-jobs--native-ended job))))))
  job)

;;;; Subprocess jobs

(defun office-reader-jobs-printable-p (value)
  "Non-nil when VALUE survives being printed and read back by a child Emacs."
  (condition-case nil
      (let ((text (prin1-to-string value)))
        (and (not (string-search "#<" text))
             (equal (read text) value)))
    (error nil)))

(defun office-reader-jobs--variable-forms ()
  "`setq' forms giving a child Emacs the customizations of `office-reader-jobs-child-variables'."
  (let (forms)
    (mapatoms
     (lambda (symbol)
       (when (and (boundp symbol)
                  (custom-variable-p symbol)
                  (cl-some (lambda (regexp) (string-match-p regexp (symbol-name symbol)))
                           office-reader-jobs-child-variables)
                  (not (cl-some (lambda (regexp) (string-match-p regexp (symbol-name symbol)))
                                office-reader-jobs-excluded-variables)))
         (let ((value (default-value symbol))
               (standard (get symbol 'standard-value)))
           (when (and standard
                      (not (equal value (condition-case nil (eval (car standard) t)
                                          (error value))))
                      (office-reader-jobs-printable-p value))
             (push `(setq ,symbol ',value) forms))))))
    forms))

(defun office-reader-jobs-run-emacs (job form &optional load-path-dirs)
  "Run FORM in a child `emacs --batch' for JOB and succeed with what it returns.
The child loads the package from LOAD-PATH-DIRS (default `load-path' entries
of this Emacs that hold office-reader) and prints FORM's value readably; the
parent reads it back, so FORM returns plain data.  A form that signals fails
the job with the child's message.  Cancelling kills the child."
  (let* ((output (generate-new-buffer " *office-reader-job*" t))
         (errors (generate-new-buffer " *office-reader-job-err*" t))
         (dirs (or load-path-dirs
                   (delete-dups
                    (mapcar #'directory-file-name
                            (cl-remove-if-not
                             (lambda (dir) (file-exists-p (expand-file-name "office-reader.el" dir)))
                             load-path)))))
         (script `(condition-case err
                      (progn ,@(office-reader-jobs--variable-forms)
                             (prin1 (list 'ok ,form)))
                    (error (prin1 (list 'error (error-message-string err))))))
         (command (append (list office-reader-jobs-emacs-program "--batch" "-Q")
                          (apply #'append (mapcar (lambda (d) (list "-L" d)) dirs))
                          (list "--eval" (prin1-to-string
                                          `(setq office-reader-module-directory
                                                 ,(bound-and-true-p office-reader-module-directory)))
                                "--eval" (prin1-to-string script))))
         (process (condition-case err
                      (make-process
                       :name "office-reader-job"
                       :buffer output
                       :command command
                       :noquery t
                       :connection-type 'pipe
                       :stderr errors
                       :sentinel
                       (lambda (process _event)
                         (unless (process-live-p process)
                           (office-reader-jobs--process-ended job process output errors))))
                    (error
                     (when (buffer-live-p output) (kill-buffer output))
                     (when (buffer-live-p errors) (kill-buffer errors))
                     (signal (car err) (cdr err))))))
    (setf (office-reader-job-process job) process)
    (setf (office-reader-job-cancel-fn job)
          (lambda (job)
            (setf (office-reader-job-error job) 'cancelled)
            (when (process-live-p process) (kill-process process))
            job))
    process))

(defun office-reader-jobs--process-ended (job process output errors)
  "Settle JOB, whose child PROCESS ended, from its OUTPUT buffer.
ERRORS is the buffer of the child's standard error.  A sentinel can run twice
for one process (an exit and a kill); the second call finds the buffers gone
and does nothing."
  (when (buffer-live-p output)
    (let ((text (with-current-buffer output (buffer-string)))
          (err-text (if (buffer-live-p errors)
                        (string-trim (with-current-buffer errors (buffer-string)))
                      "")))
      (kill-buffer output)
      (when (buffer-live-p errors) (kill-buffer errors))
      (office-reader-jobs--settle-process job process text err-text))))

(defun office-reader-jobs--settle-process (job process text &optional err-text)
  "End JOB from the TEXT its child PROCESS printed."
  (if (eq (office-reader-job-error job) 'cancelled)
      (progn
        (setf (office-reader-job-error job) nil)
        (office-reader-jobs-cancelled job))
    (let ((parsed (condition-case nil (car (read-from-string text)) (error nil))))
      (pcase parsed
        (`(ok ,value) (office-reader-jobs-succeed job value))
        (`(error ,message) (office-reader-jobs-fail job message))
        (_ (office-reader-jobs-fail
            job (if (and (stringp err-text) (not (string-empty-p err-text)))
                    (format "the background Emacs ended with status %s: %s"
                            (process-exit-status process) err-text)
                  (format "the background Emacs ended with status %s"
                          (process-exit-status process)))))))))

;;;; Guards

(defun office-reader-jobs--query-kill-emacs ()
  "Ask before Emacs exits with jobs running; non-nil lets it exit."
  (let ((running (office-reader-jobs--running)))
    (or (null running)
        (yes-or-no-p (format "%d office-reader background job%s still running (%s); kill Emacs anyway? "
                             (length running) (if (cdr running) "s are" " is")
                             (mapconcat #'office-reader-job-name running ", "))))))

(defun office-reader-jobs--query-kill-buffer ()
  "Ask before killing a buffer a job works on; non-nil lets it die."
  (let ((jobs (office-reader-jobs-buffer-jobs)))
    (or (null jobs)
        (when (yes-or-no-p (format "%s is still running in this buffer; cancel it and kill the buffer? "
                                   (mapconcat #'office-reader-job-name jobs ", ")))
          (dolist (job jobs)
            (ignore-errors (office-reader-jobs-cancel job)))
          t))))

(add-hook 'kill-emacs-query-functions #'office-reader-jobs--query-kill-emacs)
(add-hook 'kill-buffer-query-functions #'office-reader-jobs--query-kill-buffer)

(provide 'office-reader-jobs)
;;; office-reader-jobs.el ends here
