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
  "Return CMD's menu path as a list of strings."
  (let ((menu (alist-get 'menu cmd))
        (location (alist-get 'location cmd)))
    (cond
     ((vectorp menu) (append menu nil))
     ((and (stringp menu) (not (string-empty-p menu))) (split-string menu " › "))
     ((and (stringp location) (not (string-empty-p location)))
      (split-string location " › "))
     (t nil))))

(defun office-reader-import--nonempty (value)
  "Return VALUE when it is a non-empty string, else nil."
  (and (stringp value) (not (string-empty-p value)) value))

(defun office-reader-import--normalise (cmd)
  "Return the normalised alist for the engine command CMD."
  (let ((id (alist-get 'id cmd)))
    (unless (office-reader-import--nonempty id)
      (error "Engine command without id: %S" cmd))
    `((id . ,id)
      (label . ,(or (alist-get 'label cmd) ""))
      (menu . ,(vconcat (office-reader-import--menu cmd)))
      (shortcut . ,(or (office-reader-import--nonempty (alist-get 'shortcut cmd))
                       (office-reader-import--nonempty (alist-get 'shortcut_other cmd))
                       :null))
      (shortcut_mac . ,(or (office-reader-import--nonempty (alist-get 'shortcut_mac cmd))
                           :null))
      (params . ,(or (office-reader-import--nonempty (alist-get 'params cmd)) :null))
      (mutates . ,(pcase (alist-get 'mutates cmd 'absent)
                    ('absent :null) ('nil :false) (_ t))))))

(defun office-reader-import-catalog ()
  "Command-line entry point; see the file commentary."
  (pcase-let* ((`(,format ,dump ,source ,rev) command-line-args-left)
               (root office-reader-import--engines-dir)
               (raw (with-temp-buffer
                      (insert-file-contents dump)
                      (json-parse-buffer :object-type 'alist :array-type 'array
                                         :null-object nil :false-object nil)))
               (cmds (append (if (vectorp raw) raw (alist-get 'commands raw)) nil))
               (ids (mapcar (lambda (c) (alist-get 'id c)) cmds)))
    (setq command-line-args-left nil)
    (unless (and format dump source rev)
      (error "Usage: FORMAT DUMP.json SOURCE REV"))
    (when (/= (length ids) (length (delete-dups (copy-sequence ids))))
      (error "Duplicate engine ids in %s" dump))
    (make-directory root t)
    (with-temp-file (expand-file-name (format "%s.json" format) root)
      (insert (json-serialize
               `((source . ,source) (rev . ,rev)
                 (commands . ,(vconcat (mapcar #'office-reader-import--normalise cmds))))))
      (json-pretty-print-buffer))
    (message "%s: %d commands" format (length cmds))))

;;; import-engine-catalog.el ends here
