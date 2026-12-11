;;; import-engine-catalog.el --- Normalise an engine command dump  -*- lexical-binding: t; -*-

;; Usage:
;;   emacs --batch -l tools/import-engine-catalog.el \
;;     -f office-reader-import-catalog FORMAT DUMP.json SOURCE REV
;;
;; Writes command-map/engines/FORMAT.json with the shape documented in
;; command-map/CONVENTIONS.md.

;;; Code:

(require 'json)
(require 'seq)
(require 'subr-x)

(defconst office-reader-import--engines-dir
  (expand-file-name "../command-map/engines/" (file-name-directory load-file-name))
  "Destination directory, resolved while this file is loaded.")

(defun office-reader-import--menu (cmd)
  "Return CMD's menu path as a list of strings.
An empty or missing menu falls back to the `location' path."
  (let ((menu (alist-get 'menu cmd))
        (location (alist-get 'location cmd)))
    (cond
     ((and (vectorp menu) (> (length menu) 0)) (append menu nil))
     ((and (stringp menu) (not (string-empty-p menu))) (split-string menu " › "))
     ((and (stringp location) (not (string-empty-p location)))
      (split-string location " › "))
     (t nil))))

(defun office-reader-import--string (cmd key)
  "Return CMD's KEY when it is a non-empty string, nil when absent, null or empty.
Signal an error for any other value."
  (let ((value (alist-get key cmd)))
    (cond
     ((memq value '(nil :null)) nil)
     ((stringp value) (and (not (string-empty-p value)) value))
     (t (error "Engine command %s: %s is not a string: %S"
               (alist-get 'id cmd) key value)))))

(defun office-reader-import--normalise (cmd)
  "Return the normalised alist for the engine command CMD."
  `((id . ,(alist-get 'id cmd))
    (label . ,(or (office-reader-import--string cmd 'label) ""))
    (menu . ,(vconcat (office-reader-import--menu cmd)))
    (shortcut . ,(or (office-reader-import--string cmd 'shortcut)
                     (office-reader-import--string cmd 'shortcut_other)
                     :null))
    (shortcut_mac . ,(or (office-reader-import--string cmd 'shortcut_mac) :null))
    (params . ,(or (office-reader-import--string cmd 'params) :null))
    (mutates . ,(pcase (alist-get 'mutates cmd :null)
                  (:null :null) (:false :false) ('t t)
                  (value (error "Engine command %s: mutates is not a boolean: %S"
                                (alist-get 'id cmd) value))))))

(defun office-reader-import-write (format dump source rev dir)
  "Normalise the engine DUMP of FORMAT into DIR/FORMAT.json.
SOURCE and REV identify the engine.  Return the number of commands."
  (let* ((raw (with-temp-buffer
                (insert-file-contents dump)
                (json-parse-buffer :object-type 'alist :array-type 'array
                                   :null-object :null :false-object :false)))
         (cmds (append (if (vectorp raw) raw (alist-get 'commands raw)) nil))
         (ids (mapcar (lambda (c)
                        (let ((id (alist-get 'id c)))
                          (unless (and (stringp id) (not (string-empty-p id)))
                            (error "Engine command without id: %S" c))
                          id))
                      cmds)))
    (when (/= (length ids) (length (delete-dups (copy-sequence ids))))
      (error "Duplicate engine ids in %s" dump))
    (make-directory dir t)
    (with-temp-file (expand-file-name (format "%s.json" format) dir)
      (setq buffer-file-coding-system 'utf-8-unix)
      ;; `json-serialize' returns unibyte UTF-8; decode it so non-ASCII
      ;; labels stay characters instead of octal escapes.
      (insert (decode-coding-string
               (json-serialize
                `((source . ,source) (rev . ,rev)
                  (commands . ,(vconcat (mapcar #'office-reader-import--normalise cmds)))))
               'utf-8))
      (json-pretty-print-buffer))
    (length cmds)))

(defun office-reader-import-catalog ()
  "Command-line entry point; see the file commentary."
  (pcase-let ((`(,format ,dump ,source ,rev) command-line-args-left))
    (setq command-line-args-left nil)
    (unless (and format dump source rev)
      (error "Usage: FORMAT DUMP.json SOURCE REV"))
    (message "%s: %d commands" format
             (office-reader-import-write format dump source rev
                                         office-reader-import--engines-dir))))

;;; import-engine-catalog.el ends here
