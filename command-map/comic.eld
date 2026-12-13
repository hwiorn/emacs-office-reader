;; Comic book command map (own module office-reader-comic-dyn: ui.* rows only).  -*- lisp-data -*-
;; Schema and key/Evil conventions: command-map/CONVENTIONS.md.
;; Reading keys follow YACReader (docs/command-map/comic.org lists each), written as the
;; lower-case keystroke YACReader's letters are; where a YACReader letter is a scroll key
;; of the other paged formats (j k h l) the arrow keys scroll and Evil motion keeps j k h l.
;; SPC scrolls then turns the page as in the other formats, so auto-scroll takes C-SPC and b.
(
 ;; ---------------------------------------------------------------- File
 (:id "ui.export" :ko "내보내기" :en "Export page images…" :menu ("File") :mode both)
 (:id "ui.save-as" :ko "다른 이름으로 저장" :en "Save As…" :menu ("File") :keys (:mac "s-S") :mode both)
 (:id "ui.save" :ko "저장" :en "Save" :menu ("File") :keys (:emacs "C-x C-s" :mac "s-s" :cua "C-s")
  :strip t :mode edit)
 (:id "ui.document-info" :ko "만화 정보" :en "Comic info (ComicInfo)" :menu ("File")
  :keys (:emacs "i") :evil (:motion "g i") :context (page) :mode both)
 (:id "ui.open-comic" :ko "같은 폴더의 만화 열기" :en "Open comic in this folder…" :menu ("File")
  :keys (:emacs "o") :evil (:motion "g o") :mode both)
 (:id "ui.options" :ko "옵션" :en "Options…" :menu ("File") :keys (:emacs "C") :mode both)
 (:id "ui.quit-window" :ko "창 닫기" :en "Quit window" :keys (:emacs "q" :office "<escape>")
  :evil (:motion "q") :mode view)

 ;; ---------------------------------------------------------------- Pages
 (:id "ui.next-page" :ko "다음 페이지" :en "Next page" :menu ("View" "Page Navigation")
  :keys (:emacs "n" :office "<next>") :evil (:motion "J") :context (page) :mode both)
 (:id "ui.previous-page" :ko "이전 페이지" :en "Previous page" :menu ("View" "Page Navigation")
  :keys (:emacs "p" :office "<prior>") :evil (:motion "K") :context (page) :mode both)
 (:id "ui.page-right" :ko "오른쪽으로 넘기기 (만화는 이전)" :en "Turn page to the right"
  :menu ("View" "Page Navigation") :keys (:office "<right>") :mode both)
 (:id "ui.page-left" :ko "왼쪽으로 넘기기 (만화는 다음)" :en "Turn page to the left"
  :menu ("View" "Page Navigation") :keys (:office "<left>") :mode both)
 (:id "ui.scroll-forward" :ko "아래로 스크롤 또는 다음 페이지" :en "Scroll down or next page"
  :menu ("View" "Page Navigation") :keys (:emacs "SPC") :mode view)
 (:id "ui.scroll-backward" :ko "위로 스크롤 또는 이전 페이지" :en "Scroll up or previous page"
  :menu ("View" "Page Navigation") :keys (:emacs "DEL") :mode view)
 (:id "ui.scroll-line-down" :ko "아래로 스크롤" :en "Scroll down" :keys (:office "<down>")
  :evil (:motion "j") :mode both)
 (:id "ui.scroll-line-up" :ko "위로 스크롤" :en "Scroll up" :keys (:office "<up>")
  :evil (:motion "k") :mode both)
 (:id "ui.scroll-left" :ko "왼쪽으로 스크롤" :en "Scroll left" :evil (:motion "h") :mode both)
 (:id "ui.scroll-right" :ko "오른쪽으로 스크롤" :en "Scroll right" :evil (:motion "l") :mode both)
 (:id "ui.first-page" :ko "첫 페이지" :en "First page" :menu ("View" "Page Navigation")
  :keys (:emacs "<" :office "<home>") :evil (:motion "g g") :mode both)
 (:id "ui.last-page" :ko "마지막 페이지" :en "Last page" :menu ("View" "Page Navigation")
  :keys (:emacs ">" :office "<end>") :evil (:motion "G") :mode both)
 (:id "ui.goto-page" :ko "페이지로 이동" :en "Go to page…" :menu ("View" "Page Navigation")
  :keys (:emacs "M-g g" :mac "s-N" :view ("G" "g")) :evil (:motion "g p") :context (page-thumbnail)
  :mode both)
 (:id "ui.next-comic" :ko "다음 만화" :en "Next comic in the folder" :menu ("View" "Page Navigation")
  :keys (:office "C-<right>") :evil (:motion "] c") :mode both)
 (:id "ui.previous-comic" :ko "이전 만화" :en "Previous comic in the folder" :menu ("View" "Page Navigation")
  :keys (:office "C-<left>") :evil (:motion "[ c") :mode both)

 ;; ---------------------------------------------------------------- Layout
 (:id "ui.double-page" :ko "두 페이지 보기" :en "Double page" :menu ("View" "Layout")
  :keys (:emacs "d") :evil (:motion "z d") :context (page) :strip t :mode both)
 (:id "ui.manga" :ko "오른쪽에서 왼쪽으로 읽기 (만화)" :en "Manga: read right to left" :menu ("View" "Layout")
  :keys (:emacs "j") :evil (:motion "z m") :context (page) :mode both)
 (:id "ui.spread-offset-increase" :ko "펼침면 짝 한 페이지 뒤로" :en "Spread offset +1"
  :menu ("View" "Layout") :keys (:emacs "C-S-<right>") :mode both)
 (:id "ui.spread-offset-decrease" :ko "펼침면 짝 한 페이지 앞으로" :en "Spread offset -1"
  :menu ("View" "Layout") :keys (:emacs "C-S-<left>") :mode both)
 (:id "ui.scroll-mode" :ko "연속 세로 스크롤 (웹툰)" :en "Continuous vertical scroll (webtoon)"
  :menu ("View" "Layout") :keys (:emacs "v") :evil (:motion "z v") :context (page) :strip t :mode both)

 ;; ---------------------------------------------------------------- Fit and zoom
 (:id "ui.fit-cycle" :ko "맞춤 순환 (너비, 높이, 페이지, 원본)" :en "Cycle fit" :menu ("View" "Zoom")
  :keys (:emacs "a") :evil (:motion "z a") :context (page) :mode both)
 (:id "ui.fit-width" :ko "너비에 맞추기" :en "Fit width" :menu ("View" "Zoom")
  :keys (:emacs ("w" "W")) :mode both)
 (:id "ui.fit-height" :ko "높이에 맞추기" :en "Fit height" :menu ("View" "Zoom") :evil (:motion "z h") :mode both)
 (:id "ui.fit-page" :ko "페이지 전체 맞추기" :en "Fit page" :menu ("View" "Zoom") :keys (:emacs "H") :mode both)
 (:id "ui.zoom-in" :ko "확대" :en "Zoom in" :menu ("View" "Zoom")
  :keys (:emacs "+" :mac "s-=" :view "=") :evil (:motion "+") :context (page) :mode both)
 (:id "ui.zoom-out" :ko "축소" :en "Zoom out" :menu ("View" "Zoom")
  :keys (:emacs "-" :mac "s--") :evil (:motion "-") :context (page) :mode both)
 (:id "ui.zoom-reset" :ko "원본 크기" :en "Original size" :menu ("View" "Zoom")
  :keys (:emacs ("0" "C-0")) :evil (:motion "=") :mode both)
 (:id "ui.rotate-left" :ko "왼쪽으로 회전" :en "Rotate left" :menu ("View" "Rotate")
  :keys (:emacs "l") :evil (:motion "z l") :context (page) :mode both)
 (:id "ui.rotate-right" :ko "오른쪽으로 회전" :en "Rotate right" :menu ("View" "Rotate")
  :keys (:emacs "r") :evil (:motion "z r") :context (page) :mode both)
 (:id "ui.invert-pages" :ko "어두운 페이지(색 반전)" :en "Dark pages (invert colours)" :menu ("View" "Image")
  :keys (:emacs "I") :evil (:motion "z i") :mode both)
 (:id "ui.adjust-image" :ko "밝기·대비·감마" :en "Brightness, contrast, gamma…" :menu ("View" "Image")
  :keys (:emacs "e") :evil (:motion "z e") :mode both)
 (:id "ui.adjust-reset" :ko "이미지 조정 초기화" :en "Reset image adjustment" :menu ("View" "Image")
  :keys (:emacs "E") :mode both)
 (:id "ui.fullscreen" :ko "전체 화면" :en "Full screen" :menu ("View")
  :keys (:emacs "f" :office "<f11>") :evil (:motion "z f") :mode both)
 (:id "ui.toggle-toolbar" :ko "도구 모음 표시/숨기기" :en "Show or hide the tool strip" :menu ("View")
  :keys (:emacs "h") :evil (:motion "z t") :mode both)

 ;; ---------------------------------------------------------------- Magnifier and auto-scroll
 (:id "ui.magnifier" :ko "돋보기" :en "Magnifier" :menu ("View" "Magnifier")
  :keys (:emacs "z") :evil (:motion "z z") :context (page) :mode both)
 (:id "ui.magnifier-size-up" :ko "돋보기 크게" :en "Magnifier larger" :menu ("View" "Magnifier")
  :keys (:emacs "]") :mode both)
 (:id "ui.magnifier-size-down" :ko "돋보기 작게" :en "Magnifier smaller" :menu ("View" "Magnifier")
  :keys (:emacs "[") :mode both)
 (:id "ui.magnifier-zoom-in" :ko "돋보기 배율 높이기" :en "Magnify more" :menu ("View" "Magnifier")
  :keys (:emacs "*") :mode both)
 (:id "ui.magnifier-zoom-out" :ko "돋보기 배율 낮추기" :en "Magnify less" :menu ("View" "Magnifier")
  :keys (:emacs "_") :mode both)
 (:id "ui.magnifier-reset" :ko "돋보기 초기화" :en "Reset magnifier" :menu ("View" "Magnifier")
  :keys (:emacs "/") :mode both)
 (:id "ui.auto-scroll" :ko "자동 스크롤 (앞으로)" :en "Auto-scroll forward" :menu ("View" "Auto-scroll")
  :keys (:emacs "C-SPC") :evil (:motion "z j") :mode both)
 (:id "ui.auto-scroll-backward" :ko "자동 스크롤 (뒤로)" :en "Auto-scroll backward" :menu ("View" "Auto-scroll")
  :keys (:emacs "b") :evil (:motion "z k") :mode both)

 ;; ---------------------------------------------------------------- Thumbnails and bookmarks
 (:id "ui.thumbnails" :ko "페이지 썸네일" :en "Page thumbnails" :menu ("View")
  :keys (:emacs "s") :evil (:motion "z s") :context (page) :strip t :mode both)
 (:id "ui.bookmark-set" :ko "이 페이지 책갈피" :en "Bookmark this page" :menu ("View" "Bookmarks")
  :keys (:emacs ("C-x r m" "C-m")) :evil (:motion "m") :context (page) :mode both)
 (:id "ui.bookmark-list" :ko "이 만화의 책갈피" :en "Bookmarks of this comic" :menu ("View" "Bookmarks")
  :keys (:emacs "M") :evil (:motion "'") :context (bookmark) :embark (office-bookmark) :mode both)
 (:id "ui.bookmark-jump" :ko "Emacs 책갈피로 이동" :en "Jump to Emacs bookmark" :menu ("View" "Bookmarks")
  :keys (:emacs "C-x r b") :mode both)

 ;; ---------------------------------------------------------------- Read-only / edit, undo
 (:id "ui.toggle-read-only" :ko "읽기 전용/편집 전환" :en "Toggle read-only/edit" :menu ("Edit")
  :keys (:emacs "C-x C-q") :strip t :mode both)
 (:id "ui.undo" :ko "실행 취소" :en "Undo" :menu ("Edit")
  :keys (:emacs "C-/" :mac "s-z" :cua "C-z") :evil (:normal "u") :context (page) :strip t :mode edit)
 (:id "ui.redo" :ko "다시 실행" :en "Redo" :menu ("Edit")
  :keys (:emacs "C-?" :mac "s-Z" :cua "C-y") :evil (:normal "C-r") :context (page) :strip t :mode edit)
 (:id "ui.undo-history" :ko "실행 취소 기록" :en "Undo history…" :menu ("Edit")
  :keys (:emacs "C-c C-/") :mode edit)

 ;; ---------------------------------------------------------------- Page editing
 (:id "ui.move-page-up" :ko "페이지를 앞으로 옮기기" :en "Move page earlier" :menu ("Edit" "Pages")
  :keys (:emacs "M-<up>") :context (page page-thumbnail) :mode edit)
 (:id "ui.move-page-down" :ko "페이지를 뒤로 옮기기" :en "Move page later" :menu ("Edit" "Pages")
  :keys (:emacs "M-<down>") :context (page page-thumbnail) :mode edit)
 (:id "ui.delete-page" :ko "페이지 삭제" :en "Delete page" :menu ("Edit" "Pages")
  :keys (:emacs "C-c C-d") :context (page page-thumbnail) :embark (office-page) :mode edit)
 (:id "ui.insert-images" :ko "이미지 삽입" :en "Insert images…" :menu ("Edit" "Pages")
  :keys (:emacs "C-c C-i") :context (page) :mode edit)
 (:id "ui.replace-image" :ko "이미지 바꾸기" :en "Replace image…" :menu ("Edit" "Pages")
  :keys (:emacs "C-c C-r") :context (page) :mode edit)
 (:id "ui.set-cover" :ko "표지로 지정" :en "Set as cover" :menu ("Edit" "Pages")
  :keys (:emacs "C-c C-f") :context (page page-thumbnail) :embark (office-page) :mode edit)
 (:id "ui.rotate-page-cw" :ko "페이지 이미지 시계 방향 회전" :en "Rotate page image clockwise"
  :menu ("Edit" "Page image") :keys (:emacs "C-c C-t r") :mode edit)
 (:id "ui.rotate-page-ccw" :ko "페이지 이미지 반시계 방향 회전" :en "Rotate page image counter-clockwise"
  :menu ("Edit" "Page image") :keys (:emacs "C-c C-t l") :mode edit)
 (:id "ui.rotate-page-180" :ko "페이지 이미지 180도 회전" :en "Turn page image upside down"
  :menu ("Edit" "Page image") :keys (:emacs "C-c C-t d") :mode edit)
 (:id "ui.crop-page" :ko "페이지 이미지 자르기" :en "Crop page image…"
  :menu ("Edit" "Page image") :keys (:emacs "C-c C-t c") :mode edit)

 ;; ---------------------------------------------------------------- Metadata
 (:id "ui.edit-metadata" :ko "ComicInfo 편집" :en "Edit ComicInfo…" :menu ("Edit" "Comic")
  :keys (:emacs "C-c C-e") :mode edit)
 (:id "ui.toggle-manga-flag" :ko "만화(오른쪽→왼쪽) 표시 전환" :en "Toggle the manga flag" :menu ("Edit" "Comic")
  :keys (:emacs "C-c C-j") :mode edit)
 (:id "ui.toggle-double-page-flag" :ko "이 페이지를 펼침면으로 표시 전환" :en "Toggle double-page flag"
  :menu ("Edit" "Comic") :keys (:emacs "C-c C-w") :context (page) :mode edit)

 ;; ---------------------------------------------------------------- Command surfaces
 (:id "ui.command-palette" :ko "도구 및 명령 찾기" :en "Find tools and commands…" :menu ("View")
  :keys (:emacs "M-X" :mac "s-k") :mode both)
 (:id "ui.ribbon" :ko "리본 메뉴" :en "Ribbon menu" :keys (:emacs "C-c .") :evil (:motion "?") :mode both)
 (:id "ui.context-menu" :ko "상황에 맞는 메뉴" :en "Context menu"
  :keys (:emacs "<menu>" :office "S-<f10>") :mode both)
)
