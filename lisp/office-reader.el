;;; office-reader.el --- View and edit office documents with Rust engines  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; Author: hwiorn
;; URL: https://github.com/hwiorn/emacs-office-reader
;; Version: 0.2.0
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
  "View and edit office documents (HWP, PDF, EPUB, XLSX, PPTX, DOCX) and images."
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

(defconst office-reader-version "0.2.0"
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
`:library' (feature that defines the mode), `:name' (display name) and,
when another format's engine shows the files, `:backend' (that format; AZW4 is a PDF).")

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
;; HML (Hancom's XML format) is read only: saving it asks for HWP or HWPX.
;;;###autoload
(add-to-list 'auto-mode-alist '("\\.[hH][mM][lL]\\'" . office-reader-hwp-mode))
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

;;;; Images (photocraft)

;; Layered and editor formats open in `office-reader-photo-mode'.  Plain PNG, JPEG,
;; WebP, GIF and BMP files keep opening in `image-mode' unless their extension is in
;; `office-reader-photo-takeover-extensions' or `office-reader-photo-open' is used.

(defconst office-reader-photo-regexp "\\.\\(?:[pP][sS][dDbB]\\|[pP][cC][rR][aA][fF][tT]\\|[oO][rR][aA]\\|[xX][cC][fF]\\|[kK][rR][aA]\\|[pP][dD][nN]\\)\\'"
  "File names that always open in `office-reader-photo-mode'.")

(defconst office-reader-photo-tiff-regexp "\\.[tT][iI][fF][fF]?\\'"
  "TIFF file names; `office-reader-photo-tiff-mode' picks photo mode for layered ones.")

(defun office-reader-photo--takeover-regexp (extensions)
  "Regexp matching file names with one of EXTENSIONS, or nil when there are none."
  (when extensions
    (concat "\\." (regexp-opt extensions t) "\\'")))

(defvar office-reader-photo--takeover-entry nil
  "The `auto-mode-alist' entry `office-reader-photo-takeover-extensions' installed.")

(defun office-reader-photo--set-takeover (symbol value)
  "Set SYMBOL to VALUE and route those extensions to `office-reader-photo-mode'."
  (set-default symbol value)
  (when office-reader-photo--takeover-entry
    (setq auto-mode-alist (delq office-reader-photo--takeover-entry auto-mode-alist)))
  (setq office-reader-photo--takeover-entry nil)
  (when-let* ((regexp (office-reader-photo--takeover-regexp value)))
    (setq office-reader-photo--takeover-entry (cons regexp 'office-reader-photo-mode))
    (push office-reader-photo--takeover-entry auto-mode-alist)))

(defcustom office-reader-photo-takeover-extensions nil
  "Extensions (without the dot, e.g. \"png\") that open in `office-reader-photo-mode'.
Plain images keep opening in `image-mode' by default; list the ones you want to edit
here, or open a single file with \\[office-reader-photo-open]."
  :type '(repeat string)
  :set #'office-reader-photo--set-takeover
  :initialize #'custom-initialize-set)

;;;###autoload
(autoload 'office-reader-photo-mode "office-reader-photo" "Major mode for images and layered documents." t)
;;;###autoload
(autoload 'office-reader-photo-open "office-reader-photo" "Open an image file in photo mode." t)


(defun office-reader-photo--layered-tiff-p (file)
  "Non-nil when the TIFF FILE holds Photoshop layers (tag 37724, ImageSourceData)."
  (ignore-errors
    (with-temp-buffer
      (set-buffer-multibyte nil)
      (let ((coding-system-for-read 'no-conversion))
        (insert-file-contents-literally file nil 0 16))
      (let* ((big (eq (aref (buffer-string) 0) ?M))
             (u16 (lambda (s o) (if big (+ (* 256 (aref s o)) (aref s (1+ o)))
                                  (+ (aref s o) (* 256 (aref s (1+ o)))))))
             (u32 (lambda (s o) (if big (+ (* 16777216 (aref s o)) (* 65536 (aref s (+ o 1)))
                                          (* 256 (aref s (+ o 2))) (aref s (+ o 3)))
                                  (+ (aref s o) (* 256 (aref s (+ o 1))) (* 65536 (aref s (+ o 2)))
                                     (* 16777216 (aref s (+ o 3))))))))
        (let ((header (buffer-string)))
          (when (= (funcall u16 header 2) 42)
            (let ((ifd (funcall u32 header 4)))
              (erase-buffer)
              (insert-file-contents-literally file nil ifd (+ ifd 2))
              (let* ((count (funcall u16 (buffer-string) 0)))
                (erase-buffer)
                (insert-file-contents-literally file nil (+ ifd 2) (+ ifd 2 (* 12 count)))
                (let ((entries (buffer-string)) found)
                  (dotimes (i count)
                    (when (= (funcall u16 entries (* 12 i)) 37724) (setq found t)))
                  found)))))))))

;;;###autoload
(defun office-reader-photo-tiff-mode ()
  "Use `office-reader-photo-mode' for a layered TIFF, `image-mode' for a flat one."
  (interactive)
  (if (and buffer-file-name (office-reader-photo--layered-tiff-p buffer-file-name))
      (office-reader-photo-mode)
    (image-mode)))

;;;###autoload
(add-to-list 'auto-mode-alist (cons office-reader-photo-regexp 'office-reader-photo-mode))
;;;###autoload
(add-to-list 'auto-mode-alist (cons office-reader-photo-tiff-regexp 'office-reader-photo-tiff-mode))

(office-reader-register-format 'photo
                               :regexp office-reader-photo-regexp
                               :mode 'office-reader-photo-mode
                               :library "office-reader-photo"
                               :name "PSD/ORA/layered TIFF")

;;;; Audio (SoundCraft)

;; `.scraft' projects open in `office-reader-audio-mode' by default.  Plain audio
;; files (WAV, FLAC, AIFF, MP3, OGG, M4A, OPUS, CAF, RAW/PCM) stay with the user's
;; existing Emacs configuration unless listed in `office-reader-audio-takeover-extensions'
;; or opened via `office-reader-audio-open'.

(defconst office-reader-audio-regexp "\\.[sS][cC][rR][aA][fF][tT]\\'"
  "File names that always open in `office-reader-audio-mode'.")

(defun office-reader-audio--takeover-regexp (extensions)
  "Regexp matching file names with one of EXTENSIONS, or nil when there are none."
  (when extensions
    (concat "\\." (regexp-opt extensions t) "\\'")))

(defvar office-reader-audio--takeover-entry nil
  "The `auto-mode-alist' entry installed by `office-reader-audio-takeover-extensions'.")

(defun office-reader-audio--set-takeover (symbol value)
  "Set SYMBOL to VALUE and route those extensions to `office-reader-audio-mode'."
  (set-default symbol value)
  (when office-reader-audio--takeover-entry
    (setq auto-mode-alist (delq office-reader-audio--takeover-entry auto-mode-alist)))
  (setq office-reader-audio--takeover-entry nil)
  (when-let* ((regexp (office-reader-audio--takeover-regexp value)))
    (setq office-reader-audio--takeover-entry (cons regexp 'office-reader-audio-mode))
    (push office-reader-audio--takeover-entry auto-mode-alist)))

(defcustom office-reader-audio-takeover-extensions nil
  "Audio extensions (without the dot, e.g. \"wav\" \"flac\") that open in `office-reader-audio-mode'.
`.scraft' sessions always open here; list plain audio extensions you want taken over,
or open any single file with \\[office-reader-audio-open]."
  :type '(repeat string)
  :set #'office-reader-audio--set-takeover
  :initialize #'custom-initialize-set)

;;;###autoload
(autoload 'office-reader-audio-mode "office-reader-audio" "Major mode for audio files and SoundCraft sessions." t)
;;;###autoload
(autoload 'office-reader-audio-open "office-reader-audio" "Open an audio file in audio mode." t)
;;;###autoload
(autoload 'office-reader-audio-open-raw "office-reader-audio" "Open a RAW PCM file in audio mode." t)
;;;###autoload
(autoload 'office-reader-audio-new "office-reader-audio" "Create a new SoundCraft audio session." t)

;;;###autoload
(add-to-list 'auto-mode-alist (cons office-reader-audio-regexp 'office-reader-audio-mode))

(office-reader-register-format 'audio
                               :regexp office-reader-audio-regexp
                               :mode 'office-reader-audio-mode
                               :library "office-reader-audio"
                               :name "Audio (SoundCraft)")

;; KEPUB (Kobo) is an EPUB; `.kepub.epub' already ends in `.epub'.  MOBI, PRC, AZW, AZW3
;; (KF8) and FB2 (also zipped) open as EPUB, read-only, and Save As EPUB.  KFX, KPF, AZW8
;; (KFX), TPZ and AZW1 (Topaz) are accepted only to be refused with the reason.
;;;###autoload
(defconst office-reader--epub-regexp
  (concat "\\.\\(?:[eE][pP][uU][bB]\\|[kK][eE][pP][uU][bB]\\|[mM][oO][bB][iI]\\|[pP][rR][cC]"
          "\\|[aA][zZ][wW]3?\\|[kK][fF]8\\|[fF][bB]2\\|[fF][bB]2\\.[zZ][iI][pP]"
          "\\|[kK][fF][xX]\\|[kK][pP][fF]\\|[aA][zZ][wW]8\\|[tT][pP][zZ]\\|[aA][zZ][wW]1\\)\\'")
  "File names that open in `office-reader-epub-mode'.")

;;;###autoload
(add-to-list 'auto-mode-alist (cons office-reader--epub-regexp 'office-reader-epub-mode))
;;;###autoload
(autoload 'office-reader-epub-mode "office-reader-epub" "Major mode for EPUB books." t)

(office-reader-register-format 'epub
                               :regexp office-reader--epub-regexp
                               :mode 'office-reader-epub-mode
                               :library "office-reader-epub"
                               :name "EPUB/KEPUB/MOBI/AZW3/FB2")

;; AZW4 (Kindle Print Replica) is a PDF inside a Kindle container: the PDF mode shows it.
;;;###autoload
(add-to-list 'auto-mode-alist '("\\.[aA][zZ][wW]4\\'" . office-reader-azw4-mode))
;;;###autoload
(autoload 'office-reader-azw4-mode "office-reader-azw4" "Major mode for Kindle Print Replica books." t)

(office-reader-register-format 'azw4
                               :regexp "\\.[aA][zZ][wW]4\\'"
                               :mode 'office-reader-azw4-mode
                               :library "office-reader-azw4"
                               :backend 'pdf
                               :name "AZW4")

;;;###autoload
(add-to-list 'auto-mode-alist '("\\.[cC][bB][zZtTrR7aA]\\'" . office-reader-comic-mode))
;;;###autoload
(autoload 'office-reader-comic-mode "office-reader-comic" "Major mode for comic books." t)

(office-reader-register-format 'comic
                               :regexp "\\.[cC][bB][zZtTrR7aA]\\'"
                               :mode 'office-reader-comic-mode
                               :library "office-reader-comic"
                               :name "CBZ/CBT/CB7/CBR/CBA")

;;;###autoload
(add-to-list 'auto-mode-alist
             '("\\.\\(?:vectorcraft\\|ai\\|eps\\|cdr\\|cmx\\|dxf\\|emf\\|wmf\\)\\'" . office-reader-vector-mode))
;;;###autoload
(autoload 'office-reader-vector-mode "office-reader-vector" "Major mode for vector drawings." t)
;;;###autoload
(autoload 'office-reader-vector-open-svg "office-reader-vector" "Open an SVG file for editing in vector mode." t)

(office-reader-register-format 'vector
                               :regexp "\\.\\(?:vectorcraft\\|ai\\|eps\\|cdr\\|cmx\\|dxf\\|emf\\|wmf\\)\\'"
                               :mode 'office-reader-vector-mode
                               :library "office-reader-vector"
                               :name "Vector drawings")

(add-to-list 'auto-mode-alist '("\\.[dD][jJ][vV][uU]?\\'" . office-reader-djvu-mode))
;;;###autoload
(autoload 'office-reader-djvu-mode "office-reader-djvu" "Major mode for DjVu documents." t)

(office-reader-register-format 'djvu
                               :regexp "\\.[dD][jJ][vV][uU]?\\'"
                               :mode 'office-reader-djvu-mode
                               :library "office-reader-djvu"
                               :name "DjVu")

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

(defvar office-reader-auxiliary-modules '(weavon)
  "Dynamic modules not tied to a single viewer major mode (e.g. `weavon').")

(defun office-reader-all-module-names ()
  "Return every module symbol that has its own dynamic library (`.so'/`.dylib'/`.dll')."
  (append (cl-loop for (format . props) in office-reader-formats
                   unless (plist-get props :backend)
                   collect format)
          (copy-sequence office-reader-auxiliary-modules)))

(defun office-reader--module-candidates (format)
  "Files that may hold FORMAT's module, in search order."
  (let* ((suffix (office-reader--module-suffix))
         (suffixes (if (equal suffix ".so") (list ".so") (list suffix ".so")))
         (build (expand-file-name (format "rust/%s-dyn/target/release/" format)
                                  office-reader-root-directory))
         (lib-prefix (if (memq system-type '(windows-nt cygwin ms-dos)) "" "lib"))
         (feature-name (symbol-name (office-reader-module-feature format))))
    (cl-loop for ext in suffixes
             for name = (concat feature-name ext)
             for lib = (concat lib-prefix (format "office_reader_%s_dyn" format) ext)
             append (list (expand-file-name name (office-reader--module-directory))
                          (expand-file-name name office-reader-lisp-directory)
                          (expand-file-name lib build)))))

(defun office-reader-module-path (format)
  "Path of FORMAT's module file, or nil when none is installed."
  (cl-find-if #'file-exists-p (office-reader--module-candidates format)))

;; `office-reader-image' rotates and flips through this function when it is defined, so it
;; is defined only when the module is there to run it.
(when (office-reader-module-path 'photo)
  (autoload 'office-reader-photo-process-image "office-reader-photo-process"
    "Apply a list of operations to image bytes with the photo engine."))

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
  "Read the name of a registered format or auxiliary module that has a dynamic library."
  (intern (completing-read "Format: " (mapcar #'symbol-name (office-reader-all-module-names))
                           nil t)))

(defun office-reader--release-url (asset)
  "Download URL of release ASSET (a file name) of `office-reader-release'."
  (format "https://github.com/%s/releases/%s/%s"
          office-reader-github-repo
          (if (equal office-reader-release "latest")
              "latest/download"
            (concat "download/" office-reader-release))
          asset))

(defun office-reader-module-url (format)
  "Download URL of FORMAT's module for this platform."
  (office-reader--release-url (office-reader-module-asset-name format)))

(defun office-reader-module-symbols-asset-name (format)
  "Release asset name of the debug symbols of FORMAT's module for this platform.
A .tar.gz of the .dSYM bundle (macOS) or the .debug file (elsewhere)."
  (pcase-let ((`(,os . ,arch) (office-reader--platform)))
    (format "office-reader-%s-dyn-%s-%s-symbols.tar.gz" format os arch)))

(defun office-reader--fetch (url)
  "Download URL into a new temporary file and return its name."
  (require 'url)
  (let* ((token (or office-reader-github-token
                    (getenv "OFFICE_READER_GITHUB_TOKEN")
                    (getenv "GITHUB_TOKEN")))
         (url-request-extra-headers
          (append (and token (not (string-empty-p token))
                       `(("Authorization" . ,(concat "Bearer " token))))
                  '(("Accept" . "application/octet-stream"))))
         (tmp (make-temp-file "office-reader-download")))
    (condition-case err
        (progn (url-copy-file url tmp t) tmp)
      (error (delete-file tmp)
             (signal (car err) (cdr err))))))

(defun office-reader--release-checksum (asset hint)
  "SHA-256 of release ASSET as the release's SHA256SUMS lists it.
HINT ends the error when the release has no such asset."
  (let ((sums (office-reader--fetch (office-reader--release-url "SHA256SUMS"))))
    (unwind-protect
        (with-temp-buffer
          (insert-file-contents sums)
          (goto-char (point-min))
          (if (re-search-forward (concat "^\\([0-9a-f]\\{64\\}\\) [ *]?"
                                         (regexp-quote asset) "$")
                                 nil t)
              (match-string 1)
            (error "Release %s lists no %s in SHA256SUMS; %s"
                   office-reader-release asset hint)))
      (delete-file sums))))

(defun office-reader--download (asset dest hint)
  "Download release ASSET to DEST, checked against the release's SHA256SUMS.
HINT ends the error when the release has no such asset."
  (let ((expected (office-reader--release-checksum asset hint))
        (tmp (office-reader--fetch (office-reader--release-url asset))))
    (unwind-protect
        (let ((actual (with-temp-buffer
                        (set-buffer-multibyte nil)
                        (insert-file-contents-literally tmp)
                        (secure-hash 'sha256 (current-buffer)))))
          (unless (equal actual expected)
            (error "Download of %s is corrupt: SHA-256 %s, SHA256SUMS says %s"
                   asset actual expected))
          (make-directory (file-name-directory dest) t)
          (rename-file tmp dest t))
      (when (file-exists-p tmp)
        (delete-file tmp)))))

;;;###autoload
(defun office-reader-download-module (format)
  "Download the prebuilt module of FORMAT from GitHub Releases and load it.
Only the library is downloaded; its debug symbols are a separate asset,
fetched by `office-reader-download-symbols' when a crash needs analysing."
  (interactive (list (office-reader--read-format)))
  (let ((dest (expand-file-name (office-reader-module-file-name format)
                                (office-reader--module-directory))))
    (office-reader--download (office-reader-module-asset-name format) dest
                            "prebuilt modules exist for macos-aarch64, linux-x86_64, linux-aarch64, windows-x86_64 and windows-aarch64; use M-x office-reader-build-module")
    (set-file-modes dest #o755)
    (module-load dest)
    (message "office-reader: installed %s" dest)
    dest))

;;;###autoload
(defun office-reader-download-symbols (format)
  "Download the debug symbols of FORMAT's prebuilt module, for crash analysis.
They go to the symbols/ folder of the module directory: a .dSYM bundle on
macOS (for atos, lldb and crash reports), a .debug file elsewhere (for gdb
and addr2line).  The module itself is unchanged.  Return the folder."
  (interactive (list (office-reader--read-format)))
  (let* ((dir (expand-file-name "symbols/" (office-reader--module-directory)))
         (archive (expand-file-name (office-reader-module-symbols-asset-name format) dir)))
    (office-reader--download (office-reader-module-symbols-asset-name format) archive
                            "releases publish symbols from v0.2.0 on, for macos-aarch64, linux-x86_64, linux-aarch64, windows-x86_64 and windows-aarch64; a module built with M-x office-reader-build-module keeps its own")
    (unwind-protect
        (with-temp-buffer
          (unless (zerop (call-process "tar" nil t nil "-xzf" archive "-C" dir))
            (error "Could not unpack %s: %s" archive (string-trim (buffer-string)))))
      (delete-file archive))
    (message "office-reader: debug symbols of the %s module are in %s" format dir)
    dir))

;;;###autoload
(defun office-reader-build-module (format)
  "Build FORMAT's module from source with `make module-FORMAT'."
  (interactive (list (office-reader--read-format)))
  (let ((default-directory office-reader-root-directory))
    (compile (format "make module-%s" format))))

(with-eval-after-load 'office-reader-core
  (require 'office-reader-annotate)
  (require 'office-reader-formats)
  (require 'office-reader-grid-import)
  (require 'office-reader-print)
  (require 'office-reader-dired-nav)
  (require 'office-reader-touch))

;;;###autoload
(autoload 'office-reader-touch-mode "office-reader-touch" "Operate Office Reader with touch or mouse only." t)
;;;###autoload
(autoload 'office-reader-save-as "office-reader-formats" "Save the document in another format." t)
;;;###autoload
(autoload 'office-reader-export "office-reader-formats" "Export a copy of the document." t)
;;;###autoload
(autoload 'office-reader-print "office-reader-print" "Print the document." t)
;;;###autoload
(autoload 'office-reader-preview-file "office-reader-preview" "Preview image spec (or text) of a file page.")
;;;###autoload
(autoload 'office-reader-preview-buffer "office-reader-preview" "Fill the preview buffer with a file page.")
;;;###autoload
(autoload 'office-reader-preview-display "office-reader-preview" "Show a file page in the preview window.")
;;;###autoload
(autoload 'office-reader-grid-import-text "office-reader-grid-import" "Import a CSV/TSV file." t)
;;;###autoload
(autoload 'office-reader-export-to-org "office-reader-to-org" "Export the current document to Org mode via Weavon." t)
;;;###autoload
(autoload 'office-reader-import-file "office-reader-weavon" "Import any Weavon-supported file to Org or another format." t)
;;;###autoload
(autoload 'office-reader-import-to-org "office-reader-weavon" "Import a file directly to Org mode via Weavon." t)
;;;###autoload
(autoload 'office-reader-weavon-convert-buffer "office-reader-weavon" "Convert the current buffer to another format via Weavon." t)
;;;###autoload
(autoload 'office-reader-weavon-convert-string "office-reader-weavon" "Convert a string between formats via Weavon.")
;;;###autoload
(autoload 'office-reader-weavon-convert-file "office-reader-weavon" "Convert a file to text via Weavon.")
;;;###autoload
(autoload 'office-reader-weavon-convert-file-to-file "office-reader-weavon" "Convert a file to another file via Weavon.")
;;;###autoload
(autoload 'office-reader-weavon-convert-string-to-file "office-reader-weavon" "Convert a string to an output file via Weavon.")
;;;###autoload
(autoload 'office-reader-weavon-readers "office-reader-weavon" "List input formats supported by Weavon.")
;;;###autoload
(autoload 'office-reader-weavon-writers "office-reader-weavon" "List output formats supported by Weavon.")
;;;###autoload
(autoload 'office-reader-weavon-version "office-reader-weavon" "Return the embedded Weavon version.")

(provide 'office-reader)

(with-eval-after-load 'dired (require 'office-reader-dired))
(with-eval-after-load 'image-dired (require 'office-reader-image-dired))
(with-eval-after-load 'image-mode (require 'office-reader-image))
;;; office-reader.el ends here
