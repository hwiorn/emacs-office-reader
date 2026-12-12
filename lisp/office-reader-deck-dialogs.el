;;; office-reader-deck-dialogs.el --- Deck dialogs that are not a command's own form  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Office Reader contributors

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; deckcraft asks the host to open "Create New Theme Colors" and "Create New
;; Theme Fonts" when `design.colors' and `design.fonts' run without
;; parameters.  Their forms are built from the dialog's own values: one field
;; per theme colour (as #RRGGBB) or font face, seeded with the current theme.
;; Every other deck dialog opens the form of its command's schema.

;;; Code:

(require 'cl-lib)
(require 'office-reader-params)
(require 'office-reader-results)

(defconst office-reader-deck-dialogs--color-slots
  '("dk1" "lt1" "dk2" "lt2" "accent1" "accent2" "accent3" "accent4" "accent5" "accent6"
    "hlink" "folHlink")
  "The twelve colours of a theme colour scheme.")

(defconst office-reader-deck-dialogs--colors-schema
  (office-reader-params-parse
   (concat "{name?: string, "
           (mapconcat (lambda (slot) (concat slot ": string"))
                      office-reader-deck-dialogs--color-slots ", ")
           "} (colours as #RRGGBB)"))
  "The fields of the theme colours form.")

(defconst office-reader-deck-dialogs--fonts-schema
  (office-reader-params-parse "{name?: string, major: string, minor: string}")
  "The fields of the theme fonts form.")

(defun office-reader-deck-dialogs--colors-params (form)
  "The `design.colors' params for the theme colours FORM plist."
  (list :colors (cl-loop for slot in office-reader-deck-dialogs--color-slots
                         append (list (office-reader-params-key slot)
                                      (plist-get form (office-reader-params-key slot))))
        :name (plist-get form :name)))

(defun office-reader-deck-dialogs--colors (format id params request _result)
  "Open the theme colours form for REQUEST."
  (let ((values (plist-get request :params)))
    (office-reader-results-open-form
     format id params "Create New Theme Colors" office-reader-deck-dialogs--colors-schema
     (append (list :name (plist-get values :name)) (plist-get values :colors))
     #'office-reader-deck-dialogs--colors-params)))

(defun office-reader-deck-dialogs--fonts (format id params request _result)
  "Open the theme fonts form for REQUEST."
  (office-reader-results-open-form
   format id params "Create New Theme Fonts" office-reader-deck-dialogs--fonts-schema
   (plist-get request :params)))

(setf (alist-get "themeColors" office-reader-dialog-kinds nil nil #'equal)
      #'office-reader-deck-dialogs--colors
      (alist-get "themeFonts" office-reader-dialog-kinds nil nil #'equal)
      #'office-reader-deck-dialogs--fonts)

(provide 'office-reader-deck-dialogs)
;;; office-reader-deck-dialogs.el ends here
