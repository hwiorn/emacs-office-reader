;;; office-reader-vector-formats.el --- Save As and Export formats of vector drawings -*- lexical-binding: t; -*-

;; Copyright (C) 2026  The emacs-office-reader authors
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The vector drawing entries of the registry in `office-reader-formats'.
;; Save formats write the drawing through the engine (`file.saveCopy', or
;; `document.exportDxf' for DXF); a format the Save As picker marks as
;; visiting leaves the buffer on the new file.  Export formats write copies:
;; PDF, DXF and raster images.  Every entry is verified by writing and
;; reopening in test/office-reader-vector-test.el.

;;; Code:

(require 'office-reader-formats)

(declare-function office-reader-vector-dyn-save "office-reader-vector-dyn")

(defun office-reader-vector-formats--save (format)
  "Writer that saves the drawing to a file as the engine's FORMAT."
  (lambda (file _options)
    (office-reader-require-module 'vector)
    (office-reader-vector-dyn-save office-reader--doc file format)
    (list file)))

(dolist (spec '((vector-vectorcraft "vectorcraft" "vectorcraft" save t
                                    ("VectorCraft 문서" . "VectorCraft document") nil)
                (vector-svg "svg" "svg" save t ("SVG" . "SVG")
                            ("웹과 다른 편집기에서 열리는 벡터 이미지" . "vector image for the web and other editors"))
                (vector-svgz "svgz" "svgz" save nil ("압축 SVG" . "Compressed SVG") nil)
                (vector-ai "ai" "ai" save t ("PDF 호환 AI" . "PDF-compatible AI")
                           ("편집 데이터를 담은 PDF 호환 파일" . "a PDF-compatible file that keeps the editing data"))
                (vector-eps "eps" "eps" save t ("EPS" . "EPS") nil)
                (vector-dxf "dxf" "dxf" save nil ("DXF" . "DXF")
                            ("CAD 교환 형식" . "CAD exchange format"))
                (vector-pdf "pdf" "pdf" export nil ("PDF" . "PDF") nil)))
  (pcase-let ((`(,id ,ext ,format ,kind ,visits ,label ,description) spec))
    (office-reader-register-save-format
     :id id :format 'vector :kind kind :visits visits :extensions (list ext)
     :label label :description description
     :writer (office-reader-vector-formats--save format))))

(defun office-reader-vector-formats--raster (engine-format)
  "Writer exporting the artboard as ENGINE-FORMAT with the options of the entry."
  (lambda (file options)
    (office-reader-formats--exec 'vector "document.export" :path file :format engine-format
                                 :ppi (plist-get options :ppi)
                                 :background (symbol-name (plist-get options :background)))
    (list file)))

(defconst office-reader-vector-formats--raster-options
  '((:key :ppi :type number :default 144 :label ("해상도 (인치당 픽셀)" . "Resolution (pixels per inch)"))
    (:key :background :type choice :default white :label ("배경" . "Background")
          :choices ((white . "white") (transparent . "transparent") (black . "black"))))
  "Options of the raster image exports.")

(dolist (spec '((vector-png "png" "png" ("PNG 이미지" . "PNG image"))
                (vector-jpeg "jpg" "jpg" ("JPEG 이미지" . "JPEG image"))
                (vector-webp "webp" "webp" ("WebP 이미지" . "WebP image"))))
  (pcase-let ((`(,id ,ext ,engine ,label) spec))
    (office-reader-register-save-format
     :id id :format 'vector :kind 'export :extensions (list ext) :label label
     :options office-reader-vector-formats--raster-options
     :writer (office-reader-vector-formats--raster engine))))

(defun office-reader-vector-formats--metafile (engine-format)
  "Writer exporting the artboard as the metafile ENGINE-FORMAT (emf or wmf)."
  (lambda (file _options)
    (office-reader-formats--exec 'vector "document.export" :path file :format engine-format)
    (list file)))

(dolist (spec '((vector-emf "emf" ("EMF 메타파일" . "EMF metafile"))
                (vector-wmf "wmf" ("WMF 메타파일" . "WMF metafile"))))
  (pcase-let ((`(,id ,ext ,label) spec))
    (office-reader-register-save-format
     :id id :format 'vector :kind 'export :extensions (list ext) :label label
     :writer (office-reader-vector-formats--metafile ext))))

(provide 'office-reader-vector-formats)
;;; office-reader-vector-formats.el ends here
