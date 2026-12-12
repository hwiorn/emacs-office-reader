;;; office-reader-dict-util.el --- Spelling dictionaries for tests  -*- lexical-binding: t; -*-

;; The engines' spelling checks use the system's dictionaries: gridcraft the
;; word list (/usr/share/dict/words), deckcraft and wordcraft a Hunspell
;; en_US dictionary (their *_DICTIONARIES folder, ~/Library/Spelling,
;; /usr/share/hunspell, ...).  A test that needs one skips without it, unless
;; OFFICE_READER_REQUIRE_DICTIONARIES is set (CI installs them).

;;; Code:

(require 'ert)

(defconst office-reader-test-word-lists
  '("/usr/share/dict/words" "/usr/share/dict/american-english" "/usr/share/dict/british-english")
  "The word lists gridcraft reads.")

(defun office-reader-test--hunspell-dirs ()
  "The folders deckcraft and wordcraft search for Hunspell dictionaries."
  (append (delq nil (mapcar #'getenv '("WORDCRAFT_DICTIONARIES" "DECKCRAFT_DICTIONARIES")))
          (list (expand-file-name "~/Library/Spelling") "/Library/Spelling"
                (expand-file-name "~/.local/share/hunspell")
                "/usr/share/hunspell" "/usr/share/myspell" "/usr/share/myspell/dicts"
                "/usr/local/share/hunspell")))

(defun office-reader-test-require-dictionary (kind)
  "Skip the calling test unless the dictionary of KIND is installed.
KIND is `word-list' (gridcraft) or `hunspell' (deckcraft, wordcraft)."
  (unless (pcase kind
            ('word-list (cl-some #'file-readable-p office-reader-test-word-lists))
            ('hunspell (cl-some (lambda (dir) (file-readable-p (expand-file-name "en_US.dic" dir)))
                                (office-reader-test--hunspell-dirs))))
    (if (getenv "OFFICE_READER_REQUIRE_DICTIONARIES")
        (error "No %s spelling dictionary is installed" kind)
      (ert-skip (format "no %s spelling dictionary is installed" kind)))))

(provide 'office-reader-dict-util)
;;; office-reader-dict-util.el ends here
