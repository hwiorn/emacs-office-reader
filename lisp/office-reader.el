;;; office-reader.el --- View and edit office documents with Rust engines  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; Author: hwiorn
;; URL: https://github.com/hwiorn/emacs-office-reader
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1"))
;; Keywords: files, docs, hwp, hwpx, office
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.
;;
;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.
;;
;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; Entry point of emacs-office-reader.  Each document format has its own
;; major mode (`office-reader-hwp-mode', ...) backed by a Rust dynamic
;; module `office-reader-FORMAT-dyn' that is loaded the first time a file of
;; that format is opened.  Modules are found in
;; `office-reader-module-directory', next to this file, or in the source
;; tree's build output; `office-reader-download-module' fetches prebuilt
;; modules from GitHub Releases and `office-reader-build-module' builds them.
;;
;; Format packages register themselves with `office-reader-register-format'.

;;; Code:

(require 'cl-lib)

(defvar url-request-extra-headers)

(defgroup office-reader nil
  "View and edit office documents (HWP, PDF, EPUB, XLSX, PPTX, DOCX)."
  :group 'applications
  :prefix "office-reader-")

(defcustom office-reader-module-directory nil
  "Directory searched first for prebuilt dynamic modules.
Downloads go here.  nil means \"office-reader/\" in `user-emacs-directory'."
  :type '(choice (const :tag "Default" nil) directory))

(defcustom office-reader-github-repo "hwiorn/emacs-office-reader"
  "GitHub repository (OWNER/REPO) that publishes prebuilt modules."
  :type 'string)

(defcustom office-reader-release "latest"
  "Release tag to download modules from (\"latest\" or e.g. \"v0.1.0\")."
  :type 'string)

(defcustom office-reader-github-token nil
  "GitHub token for downloads from private releases.
nil uses the environment variable OFFICE_READER_GITHUB_TOKEN or GITHUB_TOKEN."
  :type '(choice (const nil) string))

(defconst office-reader-version "0.1.0"
  "Version of the emacs-office-reader package.")

(defconst office-reader-lisp-directory
  (file-name-directory (file-truename (or load-file-name buffer-file-name)))
  "Directory holding the office-reader Lisp files.")

(defconst office-reader-root-directory
  (file-name-directory (directory-file-name office-reader-lisp-directory))
  "Root of the office-reader source tree.")

(define-error 'office-reader-password-required "Document requires a password")

;;;; Format registry

(defvar office-reader-formats nil
  "Registered formats: alist of FORMAT symbol to a property list.
Properties: `:regexp' (file name regexp), `:mode' (major mode),
`:library' (feature that defines the mode), `:name' (display name).")

;;;###autoload
(defun office-reader-register-format (format &rest props)
  "Register FORMAT with PROPS and associate its files with its mode.
PROPS are `:regexp', `:mode', `:library' and `:name'; see
`office-reader-formats'."
  (setf (alist-get format office-reader-formats) props)
  (let ((regexp (plist-get props :regexp))
        (mode (plist-get props :mode)))
    (unless (fboundp mode)
      (autoload mode (or (plist-get props :library) (format "office-reader-%s" format))
        nil t))
    (setq auto-mode-alist
          (cons (cons regexp mode) (assoc-delete-all regexp auto-mode-alist)))
    format))

;;;###autoload
(add-to-list 'auto-mode-alist '("\\.[hH][wW][pP][xX]?\\'" . office-reader-hwp-mode))
;;;###autoload
(autoload 'office-reader-hwp-mode "office-reader-hwp" "Major mode for HWP/HWPX documents." t)

(office-reader-register-format 'hwp
                               :regexp "\\.[hH][wW][pP][xX]?\\'"
                               :mode 'office-reader-hwp-mode
                               :library "office-reader-hwp"
                               :name "HWP/HWPX")

;;;###autoload
(add-to-list 'auto-mode-alist
             '("\\.\\(?:[xX][lL][sS][xXmMbB]?\\|[cCtT][sS][vV]\\|[oO][dD][sS]\\)\\'"
               . office-reader-grid-mode))
;;;###autoload
(autoload 'office-reader-grid-mode "office-reader-grid" "Major mode for spreadsheets." t)

(office-reader-register-format 'grid
                               :regexp "\\.\\(?:[xX][lL][sS][xXmMbB]?\\|[cCtT][sS][vV]\\|[oO][dD][sS]\\)\\'"
                               :mode 'office-reader-grid-mode
                               :library "office-reader-grid"
                               :name "XLSX/CSV")

;;;###autoload
(add-to-list 'auto-mode-alist '("\\.[pP][dD][fF]\\'" . office-reader-pdf-mode))
;;;###autoload
(autoload 'office-reader-pdf-mode "office-reader-pdf" "Major mode for PDF documents." t)

(office-reader-register-format 'pdf
                               :regexp "\\.[pP][dD][fF]\\'"
                               :mode 'office-reader-pdf-mode
                               :library "office-reader-pdf"
                               :name "PDF")

;;;###autoload
(add-to-list 'auto-mode-alist '("\\.[dD][oO][cC][xX]?\\'" . office-reader-word-mode))
;;;###autoload
(autoload 'office-reader-word-mode "office-reader-word" "Major mode for Word documents." t)

(office-reader-register-format 'word
                               :regexp "\\.[dD][oO][cC][xX]?\\'"
                               :mode 'office-reader-word-mode
                               :library "office-reader-word"
                               :name "DOCX/DOC")

;;;###autoload
(add-to-list 'auto-mode-alist '("\\.[pP][pP][tTsS][xX]?\\'" . office-reader-deck-mode))
;;;###autoload
(autoload 'office-reader-deck-mode "office-reader-deck" "Major mode for presentations." t)

(office-reader-register-format 'deck
                               :regexp "\\.[pP][pP][tTsS][xX]?\\'"
                               :mode 'office-reader-deck-mode
                               :library "office-reader-deck"
                               :name "PPTX/PPT")

;;;###autoload
(add-to-list 'auto-mode-alist '("\\.[eE][pP][uU][bB]\\'" . office-reader-epub-mode))
;;;###autoload
(autoload 'office-reader-epub-mode "office-reader-epub" "Major mode for EPUB books." t)

(office-reader-register-format 'epub
                               :regexp "\\.[eE][pP][uU][bB]\\'"
                               :mode 'office-reader-epub-mode
                               :library "office-reader-epub"
                               :name "EPUB")

;;;; Module files

(defun office-reader-module-feature (format)
  "Feature provided by the dynamic module of FORMAT."
  (intern (format "office-reader-%s-dyn" format)))

(defun office-reader--module-suffix ()
  "File name suffix of dynamic modules on this system."
  (or module-file-suffix
      (error "This Emacs was built without dynamic module support")))

(defun office-reader-module-file-name (format)
  "File name of FORMAT's module, e.g. \"office-reader-hwp-dyn.so\"."
  (concat (symbol-name (office-reader-module-feature format)) (office-reader--module-suffix)))

(defun office-reader--platform ()
  "Return (OS . ARCH) as used in release asset names."
  (cons (pcase system-type
          ('darwin "macos")
          ('gnu/linux "linux")
          ((or 'windows-nt 'cygwin 'ms-dos) "windows")
          (other (error "Unsupported system type: %s" other)))
        (cond ((string-match-p "\\`\\(aarch64\\|arm64\\)" system-configuration) "aarch64")
              ((string-match-p "\\`\\(x86_64\\|amd64\\)" system-configuration) "x86_64")
              (t (error "Unsupported architecture: %s" system-configuration)))))

(defun office-reader-module-asset-name (format)
  "Release asset name of FORMAT's module for this platform."
  (pcase-let ((`(,os . ,arch) (office-reader--platform)))
    (format "office-reader-%s-dyn-%s-%s%s" format os arch (office-reader--module-suffix))))

(defun office-reader--module-directory ()
  "Directory for downloaded modules."
  (file-name-as-directory
   (or office-reader-module-directory (locate-user-emacs-file "office-reader/"))))

(defun office-reader--module-candidates (format)
  "Files that may hold FORMAT's module, in search order."
  (let ((name (office-reader-module-file-name format))
        (build (expand-file-name (format "rust/%s-dyn/target/release/" format)
                                 office-reader-root-directory))
        (lib (concat (if (memq system-type '(windows-nt cygwin ms-dos)) "" "lib")
                     (format "office_reader_%s_dyn" format)
                     (office-reader--module-suffix))))
    (list (expand-file-name name (office-reader--module-directory))
          (expand-file-name name office-reader-lisp-directory)
          (expand-file-name lib build))))

(defun office-reader-module-path (format)
  "Path of FORMAT's module file, or nil when none is installed."
  (cl-find-if #'file-exists-p (office-reader--module-candidates format)))

(defun office-reader-require-module (format)
  "Load FORMAT's dynamic module unless it is loaded; signal when missing."
  (let ((feature (office-reader-module-feature format)))
    (unless (featurep feature)
      (let ((path (office-reader-module-path format)))
        (unless path
          (user-error "office-reader: the %s module is not installed; run M-x office-reader-download-module or M-x office-reader-build-module"
                      format))
        (module-load path)
        (unless (featurep feature)
          (error "office-reader: %s did not provide `%s'" path feature))))
    feature))

;;;; Download and build

(defun office-reader--read-format ()
  "Read a registered format name."
  (intern (completing-read "Format: " (mapcar (lambda (f) (symbol-name (car f)))
                                              office-reader-formats)
                           nil t)))

(defun office-reader-module-url (format)
  "Download URL of FORMAT's module for this platform."
  (format "https://github.com/%s/releases/%s/%s"
          office-reader-github-repo
          (if (equal office-reader-release "latest")
              "latest/download"
            (concat "download/" office-reader-release))
          (office-reader-module-asset-name format)))

(defun office-reader--download (url dest)
  "Download URL to DEST through a temporary file."
  (require 'url)
  (let* ((token (or office-reader-github-token
                    (getenv "OFFICE_READER_GITHUB_TOKEN")
                    (getenv "GITHUB_TOKEN")))
         (url-request-extra-headers
          (append (and token (not (string-empty-p token))
                       `(("Authorization" . ,(concat "Bearer " token))))
                  '(("Accept" . "application/octet-stream"))))
         (tmp (make-temp-file "office-reader-module")))
    (unwind-protect
        (progn
          (url-copy-file url tmp t)
          (let ((size (file-attribute-size (file-attributes tmp))))
            (when (< size 4096)
              (error "Download of %s is only %d bytes; the release has no module for this platform (prebuilt: macos-aarch64, linux-x86_64) or the asset does not exist; use M-x office-reader-build-module"
                     url size)))
          (make-directory (file-name-directory dest) t)
          (rename-file tmp dest t)
          (set-file-modes dest #o755))
      (when (file-exists-p tmp)
        (delete-file tmp)))))

;;;###autoload
(defun office-reader-download-module (format)
  "Download the prebuilt module of FORMAT from GitHub Releases and load it."
  (interactive (list (office-reader--read-format)))
  (let ((dest (expand-file-name (office-reader-module-file-name format)
                                (office-reader--module-directory))))
    (office-reader--download (office-reader-module-url format) dest)
    (module-load dest)
    (message "office-reader: installed %s" dest)
    dest))

;;;###autoload
(defun office-reader-build-module (format)
  "Build FORMAT's module from source with `make module-FORMAT'."
  (interactive (list (office-reader--read-format)))
  (let ((default-directory office-reader-root-directory))
    (compile (format "make module-%s" format))))

(provide 'office-reader)
;;; office-reader.el ends here
