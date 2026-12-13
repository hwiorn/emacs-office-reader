;; DjVu command map (own module office-reader-djvu-dyn: ui.* rows only; view only).  -*- lisp-data -*-
;; Schema and key/Evil conventions: command-map/CONVENTIONS.md.
;; The paged-viewer keys follow the comic map (docs/command-map/comic.org); the text
;; layer rows follow the PDF map (t w C-s M-n M-p).  DjVu cannot be edited or saved,
;; so every row is a view row and there is no Save As row; Export writes PNG or text.
(
 ;; ---------------------------------------------------------------- File
 (:id "ui.export" :ko "내보내기" :en "Export pages…" :menu ("File") :mode both)
 (:id "ui.document-info" :ko "문서 정보" :en "Document info" :menu ("File")
  :keys (:emacs "i") :evil (:motion "g i") :context (page) :mode view)
 (:id "ui.options" :ko "옵션" :en "Options…" :menu ("File") :keys (:emacs "C") :mode view)
 (:id "ui.quit-window" :ko "창 닫기" :en "Quit window" :keys (:emacs "q" :office "<escape>")
  :evil (:motion "q") :mode view)

 ;; ---------------------------------------------------------------- Pages
 (:id "ui.next-page" :ko "다음 페이지" :en "Next page" :menu ("View" "Page Navigation")
  :keys (:emacs "n" :office "<next>") :evil (:motion "J") :context (page) :mode view)
 (:id "ui.previous-page" :ko "이전 페이지" :en "Previous page" :menu ("View" "Page Navigation")
  :keys (:emacs "p" :office "<prior>") :evil (:motion "K") :context (page) :mode view)
 (:id "ui.page-right" :ko "오른쪽으로 넘기기" :en "Turn page to the right"
  :menu ("View" "Page Navigation") :keys (:office "<right>") :mode view)
 (:id "ui.page-left" :ko "왼쪽으로 넘기기" :en "Turn page to the left"
  :menu ("View" "Page Navigation") :keys (:office "<left>") :mode view)
 (:id "ui.scroll-forward" :ko "아래로 스크롤 또는 다음 페이지" :en "Scroll down or next page"
  :menu ("View" "Page Navigation") :keys (:emacs "SPC") :mode view)
 (:id "ui.scroll-backward" :ko "위로 스크롤 또는 이전 페이지" :en "Scroll up or previous page"
  :menu ("View" "Page Navigation") :keys (:emacs "DEL") :mode view)
 (:id "ui.scroll-line-down" :ko "아래로 스크롤" :en "Scroll down" :keys (:office "<down>")
  :evil (:motion "j") :mode view)
 (:id "ui.scroll-line-up" :ko "위로 스크롤" :en "Scroll up" :keys (:office "<up>")
  :evil (:motion "k") :mode view)
 (:id "ui.scroll-left" :ko "왼쪽으로 스크롤" :en "Scroll left" :evil (:motion "h") :mode view)
 (:id "ui.scroll-right" :ko "오른쪽으로 스크롤" :en "Scroll right" :evil (:motion "l") :mode view)
 (:id "ui.first-page" :ko "첫 페이지" :en "First page" :menu ("View" "Page Navigation")
  :keys (:emacs "<" :office "<home>") :evil (:motion "g g") :mode view)
 (:id "ui.last-page" :ko "마지막 페이지" :en "Last page" :menu ("View" "Page Navigation")
  :keys (:emacs ">" :office "<end>") :evil (:motion "G") :mode view)
 (:id "ui.goto-page" :ko "페이지로 이동" :en "Go to page…" :menu ("View" "Page Navigation")
  :keys (:emacs "M-g g" :mac "s-N" :view ("G" "g")) :evil (:motion "g p") :context (page-thumbnail)
  :mode view)

 ;; ---------------------------------------------------------------- Zoom, rotation, display
 (:id "ui.fit-cycle" :ko "맞춤 순환 (너비, 높이, 페이지, 원본)" :en "Cycle fit" :menu ("View" "Zoom")
  :keys (:emacs "a") :evil (:motion "z a") :context (page) :mode view)
 (:id "ui.fit-width" :ko "너비에 맞추기" :en "Fit width" :menu ("View" "Zoom")
  :keys (:emacs ("w" "W")) :mode view)
 (:id "ui.fit-height" :ko "높이에 맞추기" :en "Fit height" :menu ("View" "Zoom") :evil (:motion "z h") :mode view)
 (:id "ui.fit-page" :ko "페이지 전체 맞추기" :en "Fit page" :menu ("View" "Zoom") :keys (:emacs "H") :mode view)
 (:id "ui.zoom-in" :ko "확대" :en "Zoom in" :menu ("View" "Zoom")
  :keys (:emacs "+" :mac "s-=" :view "=") :evil (:motion "+") :context (page) :mode view)
 (:id "ui.zoom-out" :ko "축소" :en "Zoom out" :menu ("View" "Zoom")
  :keys (:emacs "-" :mac "s--") :evil (:motion "-") :context (page) :mode view)
 (:id "ui.zoom-reset" :ko "원본 크기" :en "Original size" :menu ("View" "Zoom")
  :keys (:emacs ("0" "C-0")) :evil (:motion "=") :mode view)
 (:id "ui.rotate-left" :ko "왼쪽으로 회전" :en "Rotate left" :menu ("View" "Rotate")
  :keys (:emacs "l") :evil (:motion "z l") :context (page) :mode view)
 (:id "ui.rotate-right" :ko "오른쪽으로 회전" :en "Rotate right" :menu ("View" "Rotate")
  :keys (:emacs "r") :evil (:motion "z r") :context (page) :mode view)
 (:id "ui.invert-pages" :ko "어두운 페이지(색 반전)" :en "Dark pages (invert colours)" :menu ("View" "Image")
  :keys (:emacs "I") :evil (:motion "z i") :mode view)
 (:id "ui.fullscreen" :ko "전체 화면" :en "Full screen" :menu ("View")
  :keys (:emacs "f" :office "<f11>") :evil (:motion "z f") :mode view)
 (:id "ui.toggle-toolbar" :ko "도구 모음 표시/숨기기" :en "Show or hide the tool strip" :menu ("View")
  :keys (:emacs "h") :evil (:motion "z t") :mode view)

 ;; ---------------------------------------------------------------- Outline, thumbnails, bookmarks
 (:id "ui.outline" :ko "문서 개요" :en "Outline" :menu ("View" "Navigation Panes")
  :keys (:emacs "o") :evil (:motion "o") :context (outline-entry) :mode view)
 (:id "ui.thumbnails" :ko "페이지 썸네일" :en "Page thumbnails" :menu ("View")
  :keys (:emacs "s") :evil (:motion "z s") :context (page) :strip t :mode view)
 (:id "ui.bookmark-set" :ko "이 페이지 책갈피" :en "Bookmark this page" :menu ("View" "Bookmarks")
  :keys (:emacs ("C-x r m" "C-m")) :evil (:motion "m") :context (page) :mode view)
 (:id "ui.bookmark-list" :ko "이 문서의 책갈피" :en "Bookmarks of this document" :menu ("View" "Bookmarks")
  :keys (:emacs "M") :evil (:motion "'") :context (bookmark) :embark (office-bookmark) :mode view)
 (:id "ui.bookmark-jump" :ko "Emacs 책갈피로 이동" :en "Jump to Emacs bookmark" :menu ("View" "Bookmarks")
  :keys (:emacs "C-x r b") :mode view)

 ;; ---------------------------------------------------------------- Text layer
 (:id "ui.toggle-text-view" :ko "이미지/텍스트 보기 전환" :en "Toggle image/text view" :menu ("View")
  :keys (:emacs "t") :evil (:motion "t") :mode view)
 (:id "ui.copy" :ko "복사" :en "Copy" :menu ("Edit")
  :keys (:emacs "M-w" :mac "s-c") :evil (:motion "y") :context (selection page) :embark (office-text-range) :mode view)
 (:id "ui.copy-page-text" :ko "페이지 텍스트 복사" :en "Copy page text" :menu ("Edit")
  :keys (:emacs "C-c C-w") :context (page) :embark (office-page) :mode view)
 (:id "ui.isearch-forward" :ko "찾기" :en "Find" :menu ("Edit")
  :keys (:emacs "C-s" :mac "s-f") :evil (:motion "/") :context (page) :mode view)
 (:id "ui.isearch-backward" :ko "뒤로 찾기" :en "Find backward" :menu ("Edit")
  :keys (:emacs "C-r") :mode view)
 (:id "ui.search-next" :ko "다음 찾기" :en "Find next" :menu ("Edit")
  :keys (:emacs "M-n") :evil (:motion "n") :mode view)
 (:id "ui.search-previous" :ko "이전 찾기" :en "Find previous" :menu ("Edit")
  :keys (:emacs "M-p") :evil (:motion "N") :mode view)
 (:id "ui.occur" :ko "검색 결과 목록" :en "List matches (occur)" :menu ("Edit")
  :keys (:emacs "S") :mode view)

 (:id "ui.command-palette" :ko "도구 및 명령 찾기" :en "Find tools and commands…" :menu ("View")
  :keys (:emacs "M-X" :mac "s-k") :mode both)
 (:id "ui.ribbon" :ko "리본 메뉴" :en "Ribbon menu" :keys (:emacs "C-c .") :evil (:motion "?") :mode both)
 (:id "ui.context-menu" :ko "상황에 맞는 메뉴" :en "Context menu"
  :keys (:emacs "<menu>" :office "S-<f10>") :mode both)
)
