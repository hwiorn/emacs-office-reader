;; Context-menu and Embark target vocabulary per format.  -*- lisp-data -*-
;; :context — objects that can be right-clicked; :embark — Embark target types.
((hwp
  :context (text selection paragraph table table-cell cell-block picture shape
            equation chart field hyperlink bookmark footnote endnote
            header-footer page-number memo toc page column-break section
            page-thumbnail outline-entry)
  :embark (office-text-range office-table office-table-cell office-picture
           office-shape office-hyperlink office-field office-page))
 (word
  :context (text selection paragraph list-item table table-cell cell-block
            picture shape text-box chart smartart equation field hyperlink
            bookmark footnote endnote comment revision header-footer toc
            citation caption page-thumbnail outline-entry spelling-error)
  :embark (office-text-range office-table office-table-cell office-picture
           office-shape office-hyperlink office-field office-comment
           office-revision office-page))
 (pdf
  :context (page page-thumbnail text selection link image annotation
            highlight comment form-field signature-field bookmark
            outline-entry redaction attachment)
  :embark (office-text-range office-page office-annotation office-form-field
           office-link office-image office-bookmark))
 (epub
  :context (text selection link image footnote-ref toc-entry bookmark
            source-element chapter)
  :embark (office-text-range office-link office-image office-toc-entry
           office-bookmark office-chapter))
 (grid
  :context (cell range row-header column-header corner sheet-tab chart
            picture shape comment hyperlink table pivot filter-button
            fill-handle formula-bar)
  :embark (office-cell office-range office-row office-column office-sheet
           office-chart office-picture office-shape office-hyperlink))
 (deck
  :context (slide-canvas shape text-in-shape placeholder table table-cell
            picture chart smartart media group connector slide-thumbnail
            section notes comment hyperlink)
  :embark (office-slide office-shape office-text-range office-table
           office-table-cell office-picture office-chart office-hyperlink
           office-section))
 (photo
  :context (canvas selection layer-row guide histogram)
  :embark (office-image office-selection office-layer))
 (comic
  :context (page page-thumbnail bookmark)
  :embark (office-page office-bookmark))
 (vector
  :context (object canvas)
  :embark (office-object))
 (djvu
  :context (page page-thumbnail selection bookmark outline-entry)
  :embark (office-text-range office-page office-bookmark))
 (audio
  :context (timeline track clip selection marker label-tier ruler mixer-strip plugin-slot)
  :embark (office-audio office-audio-selection office-audio-track office-audio-clip office-audio-label)))
