;; EPUB command map (rbook has no command catalog: every row is ui.*).  -*- lisp-data -*-
;; Schema and key/Evil conventions: command-map/CONVENTIONS.md.
;; Spec: "EPUB decisions (round 5)" and "Undo/redo decisions (round 6)".
;; Reading keys follow the PDF map and hwp-reader (n p SPC DEL < > o + - 0).
;; Evil "]"/"[" are prefixes here ("] ]"/"[ [" chapters, "] e"/"[ e" findings),
;; so the bare "]"/"[" page keys of the Evil conventions are not used for EPUB.
(
 ;; ---------------------------------------------------------------- Reading: pages and chapters
 (:id "ui.export" :ko "내보내기" :en "Export…" :menu ("File") :mode both)
 (:id "ui.save-as" :ko "다른 이름으로 저장" :en "Save As…" :menu ("File") :keys (:mac "s-S") :mode both)
 (:id "ui.print" :ko "인쇄" :en "Print…" :menu ("File") :keys (:mac "s-p") :mode both)
 (:id "ui.next-page" :ko "다음 페이지" :en "Next page" :menu ("View" "Navigation")
  :keys (:emacs "n" :office "<next>") :evil (:motion "J") :mode view)
 (:id "ui.previous-page" :ko "이전 페이지" :en "Previous page" :menu ("View" "Navigation")
  :keys (:emacs "p" :office "<prior>") :evil (:motion "K") :mode view)
 (:id "ui.scroll-forward" :ko "아래로 스크롤 또는 다음 페이지" :en "Scroll down or next page"
  :menu ("View" "Navigation") :keys (:emacs "SPC") :mode view)
 (:id "ui.scroll-backward" :ko "위로 스크롤 또는 이전 페이지" :en "Scroll up or previous page"
  :menu ("View" "Navigation") :keys (:emacs "DEL") :mode view)
 (:id "ui.scroll-line-down" :ko "아래로 스크롤" :en "Scroll down" :keys (:emacs "j") :mode view)
 (:id "ui.scroll-line-up" :ko "위로 스크롤" :en "Scroll up" :keys (:emacs "k") :mode view)
 (:id "ui.next-chapter" :ko "다음 장" :en "Next chapter" :menu ("View" "Navigation")
  :keys (:emacs "]") :evil (:motion "] ]") :context (chapter) :mode view)
 (:id "ui.previous-chapter" :ko "이전 장" :en "Previous chapter" :menu ("View" "Navigation")
  :keys (:emacs "[") :evil (:motion "[ [") :context (chapter) :mode view)
 (:id "ui.beginning-of-book" :ko "책의 처음" :en "Beginning of book" :menu ("View" "Navigation")
  :keys (:emacs "<" :office "<home>") :evil (:motion "g g") :mode view)
 (:id "ui.end-of-book" :ko "책의 끝" :en "End of book" :menu ("View" "Navigation")
  :keys (:emacs ">" :office "<end>") :evil (:motion "G") :mode view)
 (:id "ui.toggle-paginated" :ko "페이지/연속 스크롤 보기 전환" :en "Toggle paginated/continuous"
  :menu ("View") :keys (:emacs "c") :mode view)
 (:id "ui.restore-position" :ko "마지막 읽은 위치로 이동" :en "Go to last read position"
  :menu ("View" "Navigation") :keys (:emacs "C-c C-l") :mode view)
 (:id "ui.properties-pane" :ko "속성 창" :en "Properties Pane" :keys (:emacs "C-c C-e")
  :menu ("View" "Show") :mode both)
 (:id "ui.quit-window" :ko "창 닫기" :en "Quit window" :keys (:emacs "q") :evil (:motion "q") :mode view)

 ;; ---------------------------------------------------------------- Table of contents, links, footnotes
 (:id "ui.toc" :ko "목차" :en "Table of contents" :menu ("View" "Navigation")
  :keys (:emacs "o") :evil (:motion "o") :context (toc-entry chapter) :mode both)
 (:id "ui.goto-toc-entry" :ko "목차 항목으로 이동" :en "Go to TOC entry…" :menu ("View" "Navigation")
  :keys (:emacs "M-g t") :evil (:motion "g o") :context (toc-entry) :embark (office-toc-entry) :mode both)
 (:id "ui.follow-link" :ko "링크 열기" :en "Follow link" :keys (:emacs "RET") :evil (:motion "RET")
  :context (link footnote-ref toc-entry) :embark (office-link office-toc-entry) :mode view)
 (:id "ui.footnote-popup" :ko "각주 보기" :en "Show footnote" :keys (:emacs "C-c C-n") :evil (:motion "g f")
  :context (footnote-ref) :embark (office-link) :mode view)
 (:id "ui.history-back" :ko "뒤로" :en "Back" :menu ("View" "Navigation")
  :keys (:emacs "l" :mac "s-[") :evil (:motion "C-o") :context (text link) :mode view)
 (:id "ui.history-forward" :ko "앞으로" :en "Forward" :menu ("View" "Navigation")
  :keys (:emacs "r" :mac "s-]") :mode view)

 ;; ---------------------------------------------------------------- Bookmarks
 (:id "ui.bookmark-add" :ko "책갈피 추가" :en "Add bookmark" :menu ("View" "Bookmarks")
  :keys (:emacs "C-x r m") :evil (:motion "m") :context (text chapter) :embark (office-text-range) :mode both)
 (:id "ui.bookmark-jump" :ko "책갈피로 이동" :en "Jump to bookmark" :menu ("View" "Bookmarks")
  :keys (:emacs "C-x r b") :evil (:motion "'") :context (bookmark) :embark (office-bookmark) :mode both)
 (:id "ui.bookmark-list" :ko "책갈피 목록" :en "List bookmarks" :menu ("View" "Bookmarks")
  :keys (:emacs "C-x r l") :mode both)
 (:id "ui.bookmark-delete" :ko "책갈피 삭제" :en "Delete bookmark" :menu ("View" "Bookmarks")
  :context (bookmark) :embark (office-bookmark) :mode both)

 ;; ---------------------------------------------------------------- Read aloud
 (:id "ui.read-aloud-start" :ko "소리 내어 읽기 시작" :en "Start reading aloud" :menu ("View" "Read Aloud")
  :keys (:emacs "C-c C-a s") :context (text chapter) :embark (office-text-range office-chapter) :mode view)
 (:id "ui.read-aloud-pause" :ko "소리 내어 읽기 일시 중지/계속" :en "Pause/resume reading aloud"
  :menu ("View" "Read Aloud") :keys (:emacs "C-c C-a p") :mode view)
 (:id "ui.read-aloud-stop" :ko "소리 내어 읽기 중지" :en "Stop reading aloud" :menu ("View" "Read Aloud")
  :keys (:emacs "C-c C-a q") :mode view)
 (:id "ui.read-aloud-next-sentence" :ko "다음 문장 읽기" :en "Read next sentence" :menu ("View" "Read Aloud")
  :keys (:emacs "C-c C-a n") :mode view)

 ;; ---------------------------------------------------------------- Appearance
 (:id "ui.theme" :ko "테마(밝게/어둡게/세피아)" :en "Theme (light/dark/sepia)" :menu ("View" "Appearance")
  :keys (:emacs "d") :mode view)
 (:id "ui.font-size-increase" :ko "글꼴 크기 크게" :en "Increase font size" :menu ("View" "Appearance")
  :keys (:emacs "+" :mac "s-=" :cua "C-=") :evil (:motion "+") :mode both)
 (:id "ui.font-size-decrease" :ko "글꼴 크기 작게" :en "Decrease font size" :menu ("View" "Appearance")
  :keys (:emacs "-" :mac "s--" :cua "C--") :evil (:motion "-") :mode both)
 (:id "ui.font-size-reset" :ko "글꼴 크기 원래대로" :en "Reset font size" :menu ("View" "Appearance")
  :keys (:emacs "0" :mac "s-0" :cua "C-0") :evil (:motion "=") :mode both)
 (:id "ui.font-family" :ko "글꼴 선택" :en "Font family…" :menu ("View" "Appearance")
  :keys (:emacs "C-c C-f") :mode both)
 (:id "ui.margin" :ko "여백 너비" :en "Margins…" :menu ("View" "Appearance") :mode both)
 (:id "ui.toggle-spread" :ko "두 쪽 펼침 보기" :en "Two-page spread" :menu ("View" "Appearance") :mode both)
 (:id "ui.goto-percent" :ko "퍼센트로 이동" :en "Go to percent…" :menu ("View" "Navigation")
  :keys (:emacs "M-g %") :mode both)
 (:id "ui.lookup-word" :ko "사전에서 찾기" :en "Look up in dictionary" :menu ("Tools")
  :keys (:emacs "C-c C-d") :context (text selection) :embark (office-text-range) :mode both)
 (:id "ui.annotate-highlight" :ko "선택 영역 형광펜" :en "Highlight selection" :menu ("Comment")
  :keys (:emacs "C-c C-w h") :context (selection) :embark (office-text-range) :mode both)
 (:id "ui.annotate-note" :ko "메모 달기" :en "Add note" :menu ("Comment")
  :keys (:emacs "C-c C-w n") :context (selection text) :embark (office-text-range) :mode both)
 (:id "ui.annotations-list" :ko "형광펜·메모 목록" :en "Highlights and notes" :menu ("Comment")
  :keys (:emacs "C-c C-w l") :mode both)
 (:id "ui.line-spacing" :ko "줄 간격" :en "Line spacing…" :menu ("View" "Appearance")
  :keys (:emacs "C-c =") :mode both)

 ;; ---------------------------------------------------------------- Read-only / edit, undo
 (:id "ui.toggle-read-only" :ko "읽기 전용/편집 전환" :en "Toggle read-only/edit" :menu ("Edit")
  :keys (:emacs "C-x C-q") :strip t :mode both)
 (:id "ui.undo" :ko "실행 취소" :en "Undo" :menu ("Edit")
  :keys (:emacs "C-/" :mac "s-z" :cua "C-z") :evil (:normal "u")
  :context (text selection source-element) :strip t :mode edit)
 (:id "ui.redo" :ko "다시 실행" :en "Redo" :menu ("Edit")
  :keys (:emacs "C-?" :mac "s-Z" :cua "C-y") :evil (:normal "C-r")
  :context (text selection source-element) :strip t :mode edit)
 (:id "ui.undo-history" :ko "실행 취소 기록" :en "Undo history…" :menu ("Edit")
  :keys (:emacs "C-c C-/") :mode edit)
 (:id "ui.save" :ko "저장" :en "Save" :menu ("File")
  :keys (:emacs "C-x C-s" :mac "s-s" :cua "C-s") :strip t :mode edit)

 ;; ---------------------------------------------------------------- Source-first editing
 (:id "ui.open-chapter-source" :ko "장 원본 열기" :en "Open chapter source" :menu ("Edit" "Source")
  :keys (:emacs "C-c '") :context (text chapter toc-entry) :embark (office-chapter office-toc-entry)
  :strip t :mode both)
 (:id "ui.toggle-live-preview" :ko "실시간 미리 보기 전환" :en "Toggle live preview" :menu ("Edit" "Source")
  :keys (:emacs "C-c C-p") :strip t :mode edit)
 (:id "ui.preview-to-source" :ko "미리 보기에서 원본으로 이동" :en "Jump from preview to source"
  :menu ("Edit" "Source") :keys (:emacs "C-c C-j") :context (text image link)
  :embark (office-text-range office-image office-link) :mode edit)
 (:id "ui.source-to-preview" :ko "원본에서 미리 보기로 이동" :en "Jump from source to preview"
  :menu ("Edit" "Source") :keys (:emacs "C-c C-v") :context (source-element) :mode edit)
 (:id "ui.edit-metadata" :ko "메타데이터 편집" :en "Edit metadata…" :menu ("Edit" "Book")
  :keys (:emacs "C-c C-m") :mode edit)
 (:id "ui.split-chapter" :ko "커서 위치에서 장 나누기" :en "Split chapter at point" :menu ("Edit" "Book")
  :keys (:emacs "C-c |") :context (text source-element chapter) :embark (office-chapter) :mode edit)
 (:id "ui.merge-chapter" :ko "다음 장과 병합" :en "Merge with next chapter" :menu ("Edit" "Book")
  :keys (:emacs "C-c +") :context (chapter toc-entry) :embark (office-chapter office-toc-entry) :mode edit)
 (:id "ui.resource-add" :ko "리소스 추가(글꼴/CSS/이미지)" :en "Add resource (font/CSS/image)…"
  :menu ("Edit" "Resources") :keys (:emacs "C-c C-r a") :mode edit)
 (:id "ui.resource-remove" :ko "리소스 제거" :en "Remove resource…" :menu ("Edit" "Resources")
  :keys (:emacs "C-c C-r d") :context (image) :embark (office-image) :mode edit)
 (:id "ui.resource-rename" :ko "리소스 이름 바꾸기" :en "Rename resource…" :menu ("Edit" "Resources")
  :keys (:emacs "C-c C-r r") :context (image) :embark (office-image) :mode edit)

 ;; ---------------------------------------------------------------- Validation (epubcheck)
 (:id "ui.validate" :ko "유효성 검사(epubcheck)" :en "Validate (epubcheck)" :menu ("Tools")
  :keys (:emacs "C-c !") :strip t :mode both)
 (:id "ui.next-finding" :ko "다음 검사 결과" :en "Next finding" :menu ("Tools")
  :keys (:emacs "M-g n") :evil (:normal "] e") :mode both)
 (:id "ui.previous-finding" :ko "이전 검사 결과" :en "Previous finding" :menu ("Tools")
  :keys (:emacs "M-g p") :evil (:normal "[ e") :mode both)

 ;; ---------------------------------------------------------------- Command surfaces
 (:id "ui.command-palette" :ko "도구 및 명령 찾기" :en "Find tools and commands…" :menu ("View")
  :keys (:emacs "M-X" :mac "s-k" :cua "C-k") :mode both)
 (:id "ui.ribbon" :ko "리본 메뉴" :en "Ribbon menu" :keys (:emacs "C-c .") :evil (:motion "?") :mode both)
 (:id "ui.context-menu" :ko "상황에 맞는 메뉴" :en "Context menu"
  :keys (:emacs "<menu>" :office "S-<f10>") :mode both)
)
