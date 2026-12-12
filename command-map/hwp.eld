;; HWP/HWPX command map (rhwp engine, rhwp-studio command catalog).  -*- lisp-data -*-
;; Rows follow command-map/CONVENTIONS.md; catalog: command-map/engines/hwp.json.
;; Korean labels use Hancom Office (한글) UI terms.  :hancom keys follow Hancom
;; Office; where rhwp-studio substitutes a browser-safe key the Hancom key is used.
(
 ;;; ---------------------------------------------------------------- File
 (:id "file:new-doc" :ko "새 문서" :mode both
  :keys (:mac "s-n" :cua "C-n" :hancom "M-n"))
 (:id "file:open" :hidden "Emacs find-file opens documents")
 (:id "file:open-recent" :hidden "Emacs recentf replaces the web recent list")
 (:id "file:clear-recent" :hidden "Emacs recentf replaces the web recent list")
 (:id "file:save" :ko "저장하기" :mode edit :strip t
  :keys (:emacs "C-x C-s" :mac "s-s" :cua "C-s" :hancom "C-s"))
 (:id "file:save-as" :ko "다른 이름으로 저장하기" :mode both
  :keys (:emacs "C-x C-w" :mac "s-S" :cua "<f12>" :hancom "C-S-s"))
 (:id "file:save-as-hwp" :ko "HWP 형식으로 저장" :mode both)
 (:id "file:save-as-hwpx" :ko "HWPX 형식으로 저장" :mode both)
 (:id "file:page-setup" :hidden "duplicate of page:setup (same dialog, same F7 key)")
 (:id "file:print-to-pdf" :ko "PDF로 저장하기" :mode both)
 (:id "file:export-html" :ko "HTML로 내보내기" :mode both)
 (:id "file:export-doc" :hidden "rhwp writes HWP, HWPX, HML, HTML and PDF but has no Word .doc writer; the studio's .doc entry is not backed by the engine")
 (:id "file:print" :ko "인쇄" :mode both
  :keys (:mac "s-p" :cua "C-p" :hancom "C-p"))
 (:id "file:about" :hidden "web app about dialog; Emacs package info covers it")

 ;;; ---------------------------------------------------------------- Edit: undo, clipboard
 (:id "edit:undo" :ko "되돌리기" :mode edit :strip t
  :keys (:emacs "C-/" :mac "s-z" :cua "C-z" :hancom "C-z")
  :evil (:normal "u")
  :context (text selection paragraph table table-cell cell-block picture shape page))
 (:id "edit:redo" :ko "다시 실행" :mode edit :strip t
  :keys (:emacs "C-?" :mac "s-Z" :cua "C-y" :hancom "C-S-z")
  :evil (:normal "C-r")
  :context (text selection paragraph table table-cell cell-block picture shape page))
 (:id "edit:cut" :ko "오려 두기" :mode edit :strip t
  :keys (:emacs "C-w" :mac "s-x" :cua "C-x")
  :evil (:visual "d")
  :context (selection cell-block picture shape equation chart)
  :embark (office-text-range office-table-cell office-picture office-shape))
 (:id "edit:copy" :ko "복사하기" :mode both :strip t
  :keys (:emacs "M-w" :mac "s-c" :cua "C-c")
  :evil (:visual "y")
  :context (selection cell-block picture shape equation chart)
  :embark (office-text-range office-table-cell office-picture office-shape))
 (:id "edit:paste" :ko "붙이기" :mode edit :strip t
  :keys (:emacs "C-y" :mac "s-v" :cua "C-v")
  :evil (:normal "p")
  :context (text selection paragraph table-cell cell-block))
 (:id "edit:format-copy" :ko "모양 복사" :mode edit
  :keys (:mac "s-C" :cua "C-S-c" :hancom "M-c")
  :context (text selection cell-block)
  :embark (office-text-range))
 (:id "edit:format-paste" :ko "모양 붙여넣기" :mode edit
  :keys (:mac "s-V" :cua "C-S-v")
  :context (selection cell-block)
  :embark (office-text-range))
 (:id "edit:delete" :ko "지우기" :mode edit
  :keys (:hancom "C-e")
  :context (selection cell-block picture shape equation chart)
  :embark (office-text-range office-picture office-shape))
 (:id "edit:select-all" :ko "모두 선택" :mode both
  :keys (:emacs "C-x h" :mac "s-a" :cua "C-a" :hancom "C-a")
  :context (text page))

 ;;; ---------------------------------------------------------------- Edit: find, go to, history
 (:id "edit:find" :ko "찾기" :mode both :strip t
  :keys (:emacs "C-s" :mac "s-f" :cua "C-f" :hancom "C-f"))
 (:id "edit:find-replace" :ko "찾아 바꾸기" :mode edit
  :keys (:emacs "M-%" :cua "C-h" :hancom "C-<f2>"))
 (:id "ui.replace-all" :ko "모두 바꾸기" :en "Replace All" :mode edit :menu ("Edit")
  :keys (:emacs "C-M-%")
  :context (text))
 (:id "edit:find-again" :ko "다시 찾기" :mode both
  :keys (:emacs "C-c C-s" :mac "s-g" :cua "<f3>" :hancom "C-l"))
 (:id "edit:goto" :ko "찾아가기" :mode both
  :keys (:emacs "M-g g" :mac "s-G" :hancom "M-g"))
 (:id "edit:compare-documents" :ko "문서 비교" :mode both
  :keys (:hancom "M-S-v"))
 (:id "edit:document-history" :ko "문서 이력 관리" :mode both
  :keys (:hancom "C-S-h"))

 ;;; ---------------------------------------------------------------- Format: character
 (:id "format:char-shape" :ko "글자 모양" :mode edit :strip t
  :keys (:emacs "C-c C-f" :mac "s-d" :cua "C-d" :hancom "M-l")
  :evil (:normal "z l" :visual "z l")
  :context (text selection cell-block)
  :embark (office-text-range office-table-cell))
 (:id "format:bold" :ko "진하게" :mode edit :strip t
  :keys (:emacs "C-c C-b" :mac "s-b" :cua "C-b" :hancom "C-b")
  :evil (:normal "g b" :visual "g b")
  :context (selection cell-block)
  :embark (office-text-range office-table-cell))
 (:id "format:italic" :ko "기울임" :mode edit :strip t
  :keys (:emacs "C-c C-i" :mac "s-i" :cua "C-i" :hancom "C-i")
  :evil (:normal "z i" :visual "z i")
  :context (selection cell-block)
  :embark (office-text-range office-table-cell))
 (:id "format:underline" :ko "밑줄" :mode edit :strip t
  :keys (:emacs "C-c C-u" :mac "s-u" :cua "C-u" :hancom "C-u")
  :evil (:normal "z u" :visual "z u")
  :context (selection cell-block)
  :embark (office-text-range office-table-cell))
 (:id "format:strikethrough" :ko "취소선" :mode edit :menu ("Format" "Character Effects")
  :keys (:mac "s-X")
  :embark (office-text-range))
 (:id "format:emboss" :ko "양각" :mode edit :menu ("Format" "Character Effects"))
 (:id "format:engrave" :ko "음각" :mode edit :menu ("Format" "Character Effects"))
 (:id "format:outline" :ko "외곽선" :mode edit :menu ("Format" "Character Effects"))
 (:id "format:superscript" :ko "위 첨자" :mode edit :menu ("Format" "Character Effects")
  :keys (:mac "s-+" :cua "C-+" :hancom "M-S-p")
  :embark (office-text-range))
 (:id "format:subscript" :ko "아래 첨자" :mode edit :menu ("Format" "Character Effects")
  :keys (:mac "s-=" :cua "C-=" :hancom "M-S-s")
  :embark (office-text-range))
 (:id "format:font-size-increase" :ko "글자 크기 크게" :mode edit
  :keys (:emacs "C-c >" :mac "s->" :cua "C->" :hancom "M-S-e")
  :embark (office-text-range))
 (:id "format:font-size-decrease" :ko "글자 크기 작게" :mode edit
  :keys (:emacs "C-c <" :mac "s-<" :cua "C-<" :hancom "M-S-r")
  :embark (office-text-range))
 (:id "format:char-ratio-increase" :ko "장평 넓게" :mode edit :menu ("Format" "Character Effects")
  :keys (:hancom "M-S-k"))
 (:id "format:char-ratio-decrease" :ko "장평 좁게" :mode edit :menu ("Format" "Character Effects")
  :keys (:hancom "M-S-j"))
 (:id "format:char-spacing-increase" :ko "자간 넓게" :mode edit :menu ("Format" "Character Effects")
  :keys (:hancom "M-S-w"))
 (:id "format:char-spacing-decrease" :ko "자간 좁게" :mode edit :menu ("Format" "Character Effects")
  :keys (:hancom "M-S-n"))

 ;;; ---------------------------------------------------------------- Format: paragraph
 (:id "format:para-shape" :ko "문단 모양" :mode edit :strip t
  :keys (:emacs "C-c C-p" :hancom "M-t")
  :evil (:normal "z t" :visual "z t")
  :context (text selection paragraph cell-block)
  :embark (office-text-range office-table-cell))
 (:id "format:align-left" :ko "왼쪽 정렬" :mode edit :strip t
  :keys (:emacs "C-c C-a l" :mac "s-l" :cua "C-l" :hancom "C-S-l")
  :context (paragraph cell-block))
 (:id "format:align-center" :ko "가운데 정렬" :mode edit :strip t
  :keys (:emacs "C-c C-a c" :mac "s-e" :cua "C-e" :hancom "C-S-c")
  :context (paragraph cell-block))
 (:id "format:align-right" :ko "오른쪽 정렬" :mode edit :strip t
  :keys (:emacs "C-c C-a r" :mac "s-r" :cua "C-r" :hancom "C-S-r")
  :context (paragraph cell-block))
 (:id "format:align-justify" :ko "양쪽 정렬" :mode edit :strip t
  :keys (:emacs "C-c C-a j" :mac "s-j" :cua "C-j" :hancom "C-S-m")
  :context (paragraph cell-block))
 (:id "format:align-distribute" :ko "배분 정렬" :mode edit
  :keys (:emacs "C-c C-a d" :hancom "C-S-t")
  :context (paragraph))
 (:id "format:align-split" :ko "나눔 정렬" :mode edit :menu ("Format")
  :keys (:emacs "C-c C-a s"))
 (:id "format:line-spacing" :ko "줄 간격" :mode edit :menu ("Format"))
 (:id "format:line-spacing-increase" :ko "줄 간격 늘리기" :mode edit
  :keys (:hancom "M-S-z"))
 (:id "format:line-spacing-decrease" :ko "줄 간격 줄이기" :mode edit
  :keys (:hancom "M-S-a"))
 (:id "format:style-dialog" :ko "스타일" :mode edit
  :keys (:emacs "C-c C-y" :hancom "<f6>")
  :context (paragraph))
 (:id "format:apply-style" :ko "스타일 적용" :mode edit :menu ("Format")
  :context (paragraph))
 (:id "format:toggle-numbering" :ko "문단 번호 적용/해제" :mode edit :menu ("Format")
  :keys (:emacs "C-c C-n")
  :context (paragraph))
 (:id "format:toggle-bullet" :ko "글머리표 적용/해제" :mode edit :menu ("Format")
  :keys (:emacs "C-c C-l")
  :context (paragraph))
 (:id "format:apply-bullet" :ko "글머리표 적용" :mode edit :menu ("Format")
  :context (paragraph))
 (:id "format:para-num-shape" :ko "문단 번호 모양" :mode edit
  :context (paragraph))
 (:id "format:bullet-shape" :ko "글머리표 모양" :mode edit
  :context (paragraph))
 (:id "format:level-increase" :ko "한 수준 증가" :mode edit
  :keys (:emacs "C-c C-<right>" :hancom "C-<kp-subtract>")
  :context (paragraph))
 (:id "format:level-decrease" :ko "한 수준 감소" :mode edit
  :keys (:emacs "C-c C-<left>" :hancom "C-<kp-add>")
  :context (paragraph))

 ;;; ---------------------------------------------------------------- Objects (picture, shape, equation, chart)
 (:id "format:object-properties" :ko "개체 속성" :mode edit
  :context (picture shape equation chart table)
  :embark (office-picture office-shape office-table))
 (:id "insert:picture-props" :ko "그림 속성" :mode edit
  :context (picture equation)
  :embark (office-picture))
 (:id "insert:picture-delete" :ko "개체 지우기" :mode edit
  :context (picture shape equation chart)
  :embark (office-picture office-shape))
 (:id "insert:chart-data-edit" :ko "차트 데이터 편집" :mode edit
  :context (chart))
 (:id "insert:equation-edit" :ko "수식 편집" :mode edit
  :context (equation))
 (:id "insert:caption-toggle" :ko "캡션 넣기" :mode edit
  :context (picture shape equation chart)
  :embark (office-picture office-shape))
 (:id "insert:arrange-front" :ko "맨 앞으로" :mode edit :menu ("Insert" "Arrange")
  :context (picture shape chart)
  :embark (office-picture office-shape))
 (:id "insert:arrange-forward" :ko "앞으로" :mode edit :menu ("Insert" "Arrange")
  :context (picture shape chart)
  :embark (office-picture office-shape))
 (:id "insert:arrange-backward" :ko "뒤로" :mode edit :menu ("Insert" "Arrange")
  :context (picture shape chart)
  :embark (office-picture office-shape))
 (:id "insert:arrange-back" :ko "맨 뒤로" :mode edit :menu ("Insert" "Arrange")
  :context (picture shape chart)
  :embark (office-picture office-shape))
 (:id "insert:group-shapes" :ko "개체 묶기" :mode edit :menu ("Insert" "Arrange")
  :context (shape picture)
  :embark (office-shape))
 (:id "insert:ungroup-shapes" :ko "개체 풀기" :mode edit :menu ("Insert" "Arrange")
  :context (shape)
  :embark (office-shape))
 (:id "insert:rotate-cw" :ko "오른쪽으로 90도 회전" :mode edit
  :context (picture shape)
  :embark (office-picture office-shape))
 (:id "insert:rotate-ccw" :ko "왼쪽으로 90도 회전" :mode edit
  :context (picture shape)
  :embark (office-picture office-shape))
 (:id "insert:flip-horz" :ko "좌우 대칭" :mode edit
  :context (picture shape)
  :embark (office-picture office-shape))
 (:id "insert:flip-vert" :ko "상하 대칭" :mode edit
  :context (picture shape)
  :embark (office-picture office-shape))

 ;;; ---------------------------------------------------------------- Insert
 (:id "insert:image" :ko "그림 넣기" :mode edit :strip t
  :keys (:emacs "C-c C-x i" :hancom "C-n i")
  :context (text))
 (:id "insert:shape" :ko "도형" :mode edit)
 (:id "insert:textbox" :ko "글상자" :mode edit
  :keys (:hancom "C-n b"))
 (:id "insert:equation" :ko "수식" :mode edit
  :keys (:emacs "C-c C-x e" :hancom "C-m m"))
 (:id "insert:symbols" :ko "문자표" :mode edit
  :keys (:emacs "C-c C-x s" :hancom "M-<f10>"))
 (:id "insert:field" :ko "누름틀 넣기" :mode edit
  :keys (:hancom "C-k e"))
 (:id "field:edit" :ko "누름틀 고치기" :mode edit :menu ("Insert" "Field")
  :keys (:hancom "C-m k")
  :context (field)
  :embark (office-field))
 (:id "field:remove" :ko "누름틀 지우기" :mode edit :menu ("Insert" "Field")
  :context (field)
  :embark (office-field))
 (:id "insert:hyperlink" :ko "하이퍼링크" :mode edit
  :keys (:emacs "C-c C-x l" :mac "s-k" :cua "C-k" :hancom "C-k h")
  :context (text selection picture)
  :embark (office-text-range))
 (:id "hyperlink:edit" :ko "하이퍼링크 고치기" :mode edit :menu ("Insert" "Hyperlink")
  :context (hyperlink)
  :embark (office-hyperlink))
 (:id "hyperlink:remove" :ko "하이퍼링크 지우기" :mode edit :menu ("Insert" "Hyperlink")
  :context (hyperlink)
  :embark (office-hyperlink))
 (:id "insert:bookmark" :ko "책갈피" :mode edit
  :keys (:emacs "C-c C-x b" :hancom "C-k b")
  :context (text selection bookmark))
 (:id "insert:footnote" :ko "각주" :mode edit
  :keys (:emacs "C-c C-x f" :mac "M-s-f" :cua "C-M-f" :hancom "C-n n")
  :context (text))
 (:id "insert:endnote" :ko "미주" :mode edit
  :keys (:emacs "C-c C-x n" :mac "M-s-e" :cua "C-M-d" :hancom "C-n e")
  :context (text))
 (:id "insert:endnote-shape" :ko "주석 모양" :mode edit
  :context (footnote endnote))
 (:id "insert:note-close" :ko "주석 닫기" :mode edit
  :context (footnote endnote))
 (:id "ui.note-edit" :ko "주석 고치기" :en "Edit Note" :mode edit :menu ("Insert")
  :context (footnote endnote))
 (:id "ui.textbox-edit" :ko "글상자 글 고치기" :en "Edit Text Box" :mode edit :menu ("Insert")
  :context (shape))
 (:id "ui.ruby" :ko "덧말 넣기" :en "Insert Ruby" :mode edit :menu ("Insert")
  :keys (:hancom "C-n d")
  :context (text selection))
 (:id "ui.char-overlap" :ko "글자 겹침" :en "Character Overlap" :mode edit :menu ("Insert")
  :context (text selection))
 (:id "ui.memo-reply" :ko "메모 답글" :en "Reply to Memo" :mode edit :menu ("Insert")
  :context (memo))
 (:id "ui.bookmark-manage" :ko "책갈피 목록" :en "Bookmarks" :mode edit :menu ("Tools" "Bookmarks")
  :context (bookmark))
 (:id "insert:comment" :ko "메모 넣기" :mode edit
  :keys (:emacs "C-c C-x m" :mac "M-s-a" :cua "C-M-m" :hancom "C-n m")
  :context (text selection memo))
 (:id "insert:memo-here" :ko "여기에 메모 넣기" :mode edit
  :context (text))
 (:id "insert:para-band" :hidden "rhwp-studio stub (canExecute always false)")

 ;;; ---------------------------------------------------------------- Insert: captions
 (:id "insert:caption-top" :hidden "rhwp-studio stub (canExecute always false)")
 (:id "insert:caption-lt" :hidden "rhwp-studio stub (canExecute always false)")
 (:id "insert:caption-lm" :hidden "rhwp-studio stub (canExecute always false)")
 (:id "insert:caption-lb" :hidden "rhwp-studio stub (canExecute always false)")
 (:id "insert:caption-rt" :hidden "rhwp-studio stub (canExecute always false)")
 (:id "insert:caption-rm" :hidden "rhwp-studio stub (canExecute always false)")
 (:id "insert:caption-rb" :hidden "rhwp-studio stub (canExecute always false)")
 (:id "insert:caption-bottom" :hidden "rhwp-studio stub (canExecute always false)")
 (:id "insert:caption-none" :hidden "rhwp-studio stub (canExecute always false)")

 ;;; ---------------------------------------------------------------- Page
 (:id "page:setup" :ko "편집 용지" :mode edit
  :keys (:office "<f7>" :hancom "<f7>")
  :context (page section)
  :embark (office-page))
 (:id "page:page-border" :ko "쪽 테두리/배경" :mode edit
  :context (page)
  :embark (office-page))
 (:id "page:break" :ko "쪽 나누기" :mode edit
  :keys (:office "C-<return>" :hancom "C-<return>")
  :context (text))
 (:id "page:column-break" :ko "단 나누기" :mode edit
  :keys (:office "C-S-<return>" :hancom "C-S-<return>")
  :context (text column-break))
 (:id "page:col-1" :ko "단 - 하나" :mode edit)
 (:id "page:col-2" :ko "단 - 둘" :mode edit)
 (:id "page:col-3" :ko "단 - 셋" :mode edit)
 (:id "page:col-left" :hidden "rhwp's renderer lays out unequal ColumnDef widths, but its only column call (set_column_def_native) sets count, type and spacing and clears the widths, and the document model is not reachable from outside the crate, so the left/right layouts cannot be written")
 (:id "page:col-right" :hidden "rhwp's renderer lays out unequal ColumnDef widths, but its only column call (set_column_def_native) sets count, type and spacing and clears the widths, and the document model is not reachable from outside the crate, so the left/right layouts cannot be written")
 (:id "page:col-settings" :ko "다단 설정" :mode edit
  :keys (:hancom "C-M-<return>")
  :context (column-break section))
 (:id "page:section-settings" :ko "구역 설정" :mode edit
  :context (section page)
  :embark (office-page))
 (:id "page:new-page-num" :ko "새 번호로 시작" :mode edit
  :context (page-number page))
 (:id "page:hide-current" :ko "현재 쪽만 감추기" :mode edit
  :context (page header-footer page-number))
 (:id "page:hide" :ko "감추기" :mode edit :menu ("Page")
  :keys (:hancom "C-m s")
  :context (page))

 ;;; ---------------------------------------------------------------- Page: header/footer
 (:id "page:header-create" :ko "머리말" :mode edit
  :keys (:hancom "C-n h")
  :context (page header-footer))
 (:id "page:footer-create" :ko "꼬리말" :mode edit
  :context (page header-footer))
 (:id "page:apply-hf-template" :ko "머리말/꼬리말 마당" :mode edit
  :context (header-footer))
 (:id "page:headerfooter-close" :ko "머리말/꼬리말 닫기" :mode edit :menu ("Page" "Header")
  :keys (:hancom "S-<escape>")
  :context (header-footer))
 (:id "ui.header-edit" :ko "머리말 고치기" :en "Edit Header" :mode edit :menu ("Page" "Header")
  :context (header-footer))
 (:id "ui.footer-edit" :ko "꼬리말 고치기" :en "Edit Footer" :mode edit :menu ("Page" "Header")
  :context (header-footer))
 (:id "ui.master-page-create" :ko "바탕쪽 만들기" :en "Create Master Page" :mode edit :menu ("Page")
  :context (page))
 (:id "ui.master-page-edit" :ko "바탕쪽 고치기" :en "Edit Master Page" :mode edit :menu ("Page")
  :context (page))
 (:id "ui.master-page-delete" :ko "바탕쪽 지우기" :en "Delete Master Page" :mode edit :menu ("Page")
  :context (page))
 (:id "page:headerfooter-delete" :ko "머리말/꼬리말 지우기" :mode edit :menu ("Page" "Header")
  :context (header-footer))
 (:id "page:headerfooter-prev" :ko "이전 머리말/꼬리말" :mode edit :menu ("Page" "Header")
  :context (header-footer))
 (:id "page:headerfooter-next" :ko "다음 머리말/꼬리말" :mode edit :menu ("Page" "Header")
  :context (header-footer))
 (:id "page:hide-headerfooter" :ko "머리말/꼬리말 현재 쪽 감추기" :mode edit :menu ("Page" "Header")
  :context (header-footer))
 (:id "page:insert-field-pagenum" :ko "쪽 번호 넣기" :mode edit :menu ("Page" "Header")
  :context (header-footer page-number))
 (:id "page:insert-field-totalpage" :ko "전체 쪽수 넣기" :mode edit :menu ("Page" "Header")
  :context (header-footer page-number))
 (:id "page:insert-field-filename" :ko "파일 이름 넣기" :mode edit :menu ("Page" "Header")
  :context (header-footer))

 ;;; ---------------------------------------------------------------- Table
 (:id "table:create" :ko "표 만들기" :mode edit :strip t
  :keys (:emacs "C-c C-t" :hancom "C-n t")
  :context (text))
 (:id "table:cell-props" :ko "표/셀 속성" :mode edit
  :context (table table-cell cell-block)
  :embark (office-table office-table-cell))
 (:id "table:border-each" :ko "각 셀마다 적용" :mode edit
  :context (table-cell cell-block)
  :embark (office-table-cell))
 (:id "table:border-one" :ko "하나의 셀처럼 적용" :mode edit
  :context (cell-block)
  :embark (office-table-cell))
 (:id "table:insert-row-col" :ko "줄/칸 추가하기" :mode edit
  :keys (:hancom "M-<return>")
  :context (table table-cell cell-block)
  :embark (office-table office-table-cell))
 (:id "table:delete-row-col" :ko "줄/칸 지우기" :mode edit
  :keys (:hancom "M-<delete>")
  :context (table table-cell cell-block)
  :embark (office-table office-table-cell))
 (:id "table:insert-row-above" :ko "위쪽에 줄 추가하기" :mode edit :menu ("Table" "Insert")
  :context (table-cell cell-block)
  :embark (office-table-cell))
 (:id "table:insert-row-below" :ko "아래쪽에 줄 추가하기" :mode edit :menu ("Table" "Insert")
  :keys (:emacs "C-c C-r")
  :context (table-cell cell-block)
  :embark (office-table-cell))
 (:id "table:insert-col-left" :ko "왼쪽에 칸 추가하기" :mode edit :menu ("Table" "Insert")
  :context (table-cell cell-block)
  :embark (office-table-cell))
 (:id "table:insert-col-right" :ko "오른쪽에 칸 추가하기" :mode edit :menu ("Table" "Insert")
  :keys (:emacs "C-c C-c")
  :context (table-cell cell-block)
  :embark (office-table-cell))
 (:id "table:delete-row" :ko "줄 지우기" :mode edit :menu ("Table" "Delete")
  :keys (:emacs "C-c C-k")
  :context (table-cell cell-block)
  :embark (office-table-cell))
 (:id "table:delete-col" :ko "칸 지우기" :mode edit :menu ("Table" "Delete")
  :keys (:emacs "C-c C-d")
  :context (table-cell cell-block)
  :embark (office-table-cell))
 (:id "table:cell-merge" :ko "셀 합치기" :mode edit
  :keys (:emacs "C-c C-m")
  :evil (:visual "g m")
  :context (cell-block)
  :embark (office-table-cell))
 (:id "table:cell-split" :ko "셀 나누기" :mode edit
  :keys (:emacs "C-c C-x C-s")
  :evil (:normal "g s" :visual "g s")
  :context (table-cell cell-block)
  :embark (office-table-cell))
 (:id "table:cell-height-equal" :ko "셀 높이를 같게" :mode edit
  :context (cell-block)
  :embark (office-table-cell))
 (:id "table:cell-width-equal" :ko "셀 너비를 같게" :mode edit
  :context (cell-block)
  :embark (office-table-cell))
 (:id "table:transpose-copy" :ko "행/열 바꿈 복사" :mode both
  :context (cell-block))
 (:id "table:transpose-paste" :ko "행/열 바꿈 붙이기" :mode edit
  :context (table-cell cell-block))
 (:id "table:split" :ko "표 나누기" :mode edit :menu ("Table")
  :keys (:hancom "C-m a")
  :context (table table-cell)
  :embark (office-table))
 (:id "table:attach" :ko "표 붙이기" :mode edit :menu ("Table")
  :keys (:hancom "C-m z")
  :context (table)
  :embark (office-table))
 (:id "ui.nested-table" :ko "칸 안에 표 넣기" :en "Table in Cell" :mode edit :menu ("Table" "Insert")
  :context (table-cell))
 (:id "ui.table-fit-page" :ko "표를 쪽 폭에 맞추기" :en "Fit Table to Page" :mode edit :menu ("Table")
  :context (table table-cell))
 (:id "ui.table-column-widths" :ko "열 너비 정하기" :en "Table Column Widths" :mode edit :menu ("Table")
  :context (table table-cell))
 (:id "ui.numbering-restart" :ko "문단 번호 새로 시작" :en "Restart Numbering" :mode edit :menu ("Format")
  :context (text))
 (:id "table:delete" :ko "표 지우기" :mode edit :menu ("Table")
  :context (table)
  :embark (office-table))
 (:id "table:caption-toggle" :ko "캡션 넣기" :mode edit :menu ("Table")
  :context (table)
  :embark (office-table))
 (:id "table:formula" :ko "계산식" :mode edit :menu ("Table")
  :keys (:hancom "C-m f")
  :context (table-cell cell-block))
 (:id "table:block-formula" :ko "블록 계산식" :mode edit
  :context (cell-block))
 (:id "table:block-sum" :ko "블록 합계" :mode edit
  :context (cell-block)
  :embark (office-table-cell))
 (:id "table:block-avg" :ko "블록 평균" :mode edit
  :keys (:hancom "C-S-a")
  :context (cell-block)
  :embark (office-table-cell))
 (:id "table:block-product" :ko "블록 곱" :mode edit
  :keys (:hancom "C-S-p")
  :context (cell-block)
  :embark (office-table-cell))
 (:id "table:thousand-sep" :ko "1,000 단위 구분 쉼표" :mode edit
  :context (cell-block))
 (:id "table:decimal-add" :ko "자릿점 넣기" :mode edit
  :context (cell-block))
 (:id "table:decimal-remove" :ko "자릿점 빼기" :mode edit
  :context (cell-block))

 ;;; ---------------------------------------------------------------- View: zoom
 (:id "view:zoom-in" :ko "확대" :mode both :strip t
  :keys (:emacs "C-x C-=" :hancom "C-+"))
 (:id "view:zoom-out" :ko "축소" :mode both :strip t
  :keys (:emacs "C-x C--" :mac "s--" :cua "C--" :hancom "C--"))
 (:id "view:zoom-dialog" :ko "화면 확대/축소" :mode both)
 (:id "view:zoom-fit-page" :ko "쪽 맞춤" :mode both
  :context (page page-thumbnail)
  :embark (office-page))
 (:id "view:zoom-fit-width" :ko "폭 맞춤" :mode both
  :context (page)
  :embark (office-page))
 (:id "view:zoom-50" :ko "50%" :mode both)
 (:id "view:zoom-75" :ko "75%" :mode both)
 (:id "view:zoom-100" :ko "100%" :mode both
  :keys (:emacs "C-x C-0" :mac "s-0" :cua "C-0" :hancom "C-0"))
 (:id "view:zoom-125" :ko "125%" :mode both)
 (:id "view:zoom-150" :ko "150%" :mode both)
 (:id "view:zoom-200" :ko "200%" :mode both)
 (:id "view:zoom-300" :ko "300%" :mode both)
 (:id "view:zoom-500" :ko "500%" :mode both)

 ;;; ---------------------------------------------------------------- View: marks, memos, grid
 (:id "view:ctrl-mark" :ko "조판 부호" :mode both
  :keys (:emacs "C-c C-v c"))
 (:id "view:para-mark" :ko "문단 부호" :mode both
  :keys (:emacs "C-c C-v t"))
 (:id "view:border-transparent" :ko "투명 선" :mode both
  :keys (:emacs "C-c C-v b" :hancom "M-v t")
  :context (table))
 (:id "view:toggle-clip" :ko "잘림 보기" :mode both)
 (:id "view:form-mode" :hidden "rhwp has no form-mode state; the studio keeps this flag in the web UI only")
 (:id "view:memo-visibility" :ko "메모 보이기/숨기기" :mode both :menu ("View")
  :context (memo))
 (:id "view:memo-guides" :ko "메모 안내선" :mode both :menu ("View")
  :context (memo))
 (:id "view:memo-list" :ko "메모 내용 보기" :mode both
  :context (memo))
 (:id "view:toggle-grid" :ko "격자 보기" :mode both)
 (:id "view:grid-settings" :ko "격자 설정" :mode both)

 ;;; ---------------------------------------------------------------- View: web chrome (not offered)
 (:id "view:theme-system" :hidden "web UI chrome theme; Emacs themes style the frame")
 (:id "view:theme-light" :hidden "web UI chrome theme; Emacs themes style the frame")
 (:id "view:theme-dark" :hidden "web UI chrome theme; Emacs themes style the frame")
 (:id "view:skin-oldschool" :hidden "web UI chrome theme; Emacs themes style the frame")
 (:id "view:skin-default" :hidden "web UI chrome theme; Emacs themes style the frame")
 (:id "view:skin-flat" :hidden "web UI chrome theme; Emacs themes style the frame")
 (:id "view:toolbox-basic" :hidden "web toolbar toggle; header-line tool strip replaces it")
 (:id "view:toolbox-format" :hidden "web toolbar toggle; header-line tool strip replaces it")
 (:id "tool:options" :hidden "web preferences dialog; Emacs customize group replaces it")

 ;;; ---------------------------------------------------------------- ui: read/edit, palette, menus, undo history
 (:id "ui.properties-pane" :ko "속성 창" :en "Properties Pane" :keys (:emacs "C-c C-e") :menu ("View" "Show") :mode both)
 (:id "ui.toggle-read-only" :ko "읽기 전용/편집 전환" :en "Toggle Read-Only/Edit" :mode both
  :menu ("Edit") :strip t
  :keys (:emacs "C-x C-q")
  :context (page))
 (:id "ui.command-palette" :ko "명령 찾기" :en "Command Palette" :mode both
  :menu ("Tools")
  :keys (:emacs "C-c C-SPC" :mac "s-P" :cua "C-S-SPC"))
 (:id "ui.ribbon" :ko "리본 메뉴" :en "Ribbon Menu" :mode both
  :menu ("Tools")
  :keys (:emacs "C-c ."))
 (:id "ui.ribbon-view-key" :ko "리본 메뉴" :en "Ribbon Menu" :mode view
  :keys (:emacs "?")
  :evil (:motion "?"))
 (:id "ui.context-menu" :ko "바로 가기 메뉴" :en "Context Menu" :mode both
  :keys (:emacs "S-<f10>" :office "<menu>"))
 (:id "ui.undo-history" :ko "되돌리기 목록" :en "Undo History" :mode edit
  :menu ("Edit")
  :keys (:emacs "C-c /"))

 ;;; ---------------------------------------------------------------- ui: page navigation (view mode; keys kept from hwp-reader)
 (:id "ui.page-next" :ko "다음 쪽" :en "Next Page" :mode view
  :keys (:emacs "n" :office "SPC")
  :evil (:motion "J")
  :context (page page-thumbnail))
 (:id "ui.page-previous" :ko "이전 쪽" :en "Previous Page" :mode view
  :keys (:emacs "p" :office "DEL")
  :evil (:motion "K")
  :context (page page-thumbnail))
 (:id "ui.page-first" :ko "첫 쪽" :en "First Page" :mode view
  :keys (:emacs "<")
  :evil (:motion "g g"))
 (:id "ui.page-last" :ko "마지막 쪽" :en "Last Page" :mode view
  :keys (:emacs ">")
  :evil (:motion "G"))
 (:id "ui.goto-page" :ko "쪽 찾아가기" :en "Go to Page" :mode view
  :keys (:emacs "G")
  :evil (:motion "g p"))
 (:id "ui.scroll-down" :ko "아래로 스크롤" :en "Scroll Down" :mode view
  :keys (:emacs "j")
  :evil (:motion "j"))
 (:id "ui.scroll-up" :ko "위로 스크롤" :en "Scroll Up" :mode view
  :keys (:emacs "k")
  :evil (:motion "k"))
 (:id "ui.scroll-left" :ko "왼쪽으로 스크롤" :en "Scroll Left" :mode view
  :keys (:emacs "h")
  :evil (:motion "h"))
 (:id "ui.scroll-right" :ko "오른쪽으로 스크롤" :en "Scroll Right" :mode view
  :keys (:emacs "l")
  :evil (:motion "l"))
 (:id "ui.outline" :ko "개요 보기" :en "Document Outline" :mode view
  :menu ("View")
  :keys (:emacs "o")
  :evil (:motion "o")
  :context (outline-entry))
 (:id "ui.page-thumbnails" :ko "쪽 모양 보기" :en "Page Thumbnails" :mode view
  :menu ("View")
  :keys (:emacs "T")
  :context (page-thumbnail))

 ;;; ---------------------------------------------------------------- ui: zoom and display (view-mode quick keys from hwp-reader)
 (:id "ui.zoom-in-quick" :ko "확대" :en "Zoom In" :mode view
  :keys (:emacs "=" :office "+")
  :evil (:motion "+"))
 (:id "ui.zoom-out-quick" :ko "축소" :en "Zoom Out" :mode view
  :keys (:emacs "-")
  :evil (:motion "-"))
 (:id "ui.zoom-reset" :ko "원래 크기" :en "Reset Zoom" :mode view
  :keys (:emacs "0")
  :evil (:motion "="))
 (:id "ui.fit-width" :ko "폭 맞춤" :en "Fit Width" :mode view
  :keys (:emacs "W")
  :evil (:motion "W"))
 (:id "ui.fit-height" :ko "쪽 높이 맞춤" :en "Fit Height" :mode view
  :keys (:emacs "H")
  :evil (:motion "H"))
 (:id "ui.rotate-cw" :ko "오른쪽으로 회전" :en "Rotate Clockwise" :mode view
  :menu ("View")
  :keys (:emacs "r")
  :evil (:motion "r"))
 (:id "ui.rotate-ccw" :ko "왼쪽으로 회전" :en "Rotate Counter-Clockwise" :mode view
  :menu ("View")
  :keys (:emacs "R")
  :evil (:motion "R"))
 (:id "ui.toggle-text-view" :ko "쪽 보기/텍스트 보기 전환" :en "Toggle Page/Text View" :mode view
  :menu ("View")
  :keys (:emacs "t")
  :evil (:motion "t"))
 (:id "ui.text-view-scope" :ko "텍스트 보기 범위 전환" :en "Toggle Text View Scope" :mode view
  :menu ("View")
  :keys (:emacs "m")
  :evil (:motion "M"))
 (:id "ui.dark-mode" :ko "어두운 화면" :en "Dark Mode" :mode view
  :menu ("View")
  :keys (:emacs "d")
  :evil (:motion "d"))
 (:id "ui.presentation" :ko "프레젠테이션 보기" :en "Presentation Mode" :mode view
  :menu ("View")
  :keys (:emacs "P")
  :evil (:motion "P"))
 (:id "ui.copy-page-text" :ko "쪽 텍스트 복사" :en "Copy Page Text" :mode view
  :keys (:emacs "w")
  :evil (:motion "y")
  :context (page)
  :embark (office-page))

 ;;; ---------------------------------------------------------------- ui: search, bookmarks, document
 (:id "ui.occur" :ko "전체 찾기" :en "Find All (Occur)" :mode view
  :menu ("Edit")
  :keys (:emacs "s")
  :evil (:motion "/"))
 (:id "ui.search-next" :ko "다음 찾기" :en "Next Match" :mode both
  :keys (:emacs "M-n")
  :evil (:motion "n"))
 (:id "ui.search-previous" :ko "이전 찾기" :en "Previous Match" :mode both
  :keys (:emacs "M-p")
  :evil (:motion "N"))
 (:id "ui.bookmark-set" :ko "책갈피 설정(Emacs)" :en "Set Emacs Bookmark" :mode both
  :menu ("Tools" "Bookmarks")
  :keys (:emacs "C-x r m")
  :evil (:motion "m"))
 (:id "ui.bookmark-jump" :ko "책갈피로 이동(Emacs)" :en "Jump to Emacs Bookmark" :mode both
  :menu ("Tools" "Bookmarks")
  :keys (:emacs "C-x r b")
  :evil (:motion "'"))
 (:id "ui.toggle-save-place" :ko "마지막 위치 기억" :en "Remember Last Position" :mode both
  :menu ("Tools"))
 (:id "ui.document-info" :ko "문서 정보" :en "Document Info" :mode view
  :menu ("File")
  :keys (:emacs "i")
  :evil (:motion "g i"))
 (:id "ui.revert" :ko "다시 불러오기" :en "Reload from Disk" :mode view
  :menu ("File")
  :keys (:emacs "g")
  :evil (:motion "g r"))
 (:id "ui.quit" :ko "창 닫기" :en "Quit Window" :mode view
  :keys (:emacs "q")
  :evil (:motion "q"))

 ;;; ---------------------------------------------------------------- ui: caret movement (engine layout; edit mode)
 (:id "ui.caret-forward-char" :ko "오른쪽으로 한 글자" :en "Forward Character" :mode edit
  :keys (:emacs "C-f" :office "<right>")
  :evil (:normal "l"))
 (:id "ui.caret-backward-char" :ko "왼쪽으로 한 글자" :en "Backward Character" :mode edit
  :keys (:emacs "C-b" :office "<left>")
  :evil (:normal "h"))
 (:id "ui.caret-next-line" :ko "아래 줄로" :en "Next Line" :mode edit
  :keys (:emacs "C-n" :office "<down>")
  :evil (:normal "j"))
 (:id "ui.caret-previous-line" :ko "위 줄로" :en "Previous Line" :mode edit
  :keys (:emacs "C-p" :office "<up>")
  :evil (:normal "k"))
 (:id "ui.caret-forward-word" :ko "다음 낱말로" :en "Forward Word" :mode edit
  :keys (:emacs "M-f" :office "C-<right>")
  :evil (:normal "w"))
 (:id "ui.caret-backward-word" :ko "이전 낱말로" :en "Backward Word" :mode edit
  :keys (:emacs "M-b" :office "C-<left>")
  :evil (:normal "b"))
 (:id "ui.caret-word-end" :ko "낱말 끝으로" :en "End of Word" :mode edit
  :evil (:normal "e"))
 (:id "ui.caret-line-start" :ko "줄 처음으로" :en "Beginning of Line" :mode edit
  :keys (:emacs "C-a" :office "<home>")
  :evil (:normal "0"))
 (:id "ui.caret-line-end" :ko "줄 끝으로" :en "End of Line" :mode edit
  :keys (:emacs "C-e" :office "<end>")
  :evil (:normal "$"))
 (:id "ui.caret-forward-paragraph" :ko "다음 문단으로" :en "Forward Paragraph" :mode edit
  :keys (:emacs "M-}" :office "C-<down>")
  :evil (:normal "}"))
 (:id "ui.caret-backward-paragraph" :ko "이전 문단으로" :en "Backward Paragraph" :mode edit
  :keys (:emacs "M-{" :office "C-<up>")
  :evil (:normal "{"))
 (:id "ui.caret-page-down" :ko "한 화면 아래로" :en "Page Down" :mode edit
  :keys (:emacs "C-v" :office "<next>")
  :evil (:normal "C-f"))
 (:id "ui.caret-page-up" :ko "한 화면 위로" :en "Page Up" :mode edit
  :keys (:emacs "M-v" :office "<prior>")
  :evil (:normal "C-b"))
 (:id "ui.caret-document-start" :ko "문서 처음으로" :en "Beginning of Document" :mode edit
  :keys (:emacs "M-<" :office "C-<home>")
  :evil (:normal "g g"))
 (:id "ui.caret-document-end" :ko "문서 끝으로" :en "End of Document" :mode edit
  :keys (:emacs "M->" :office "C-<end>")
  :evil (:normal "G"))

 ;;; ---------------------------------------------------------------- ui: selection (engine selection; edit mode)
 (:id "ui.set-mark" :ko "블록 시작" :en "Set Mark" :mode edit
  :keys (:emacs "C-SPC" :hancom "<f3>"))
 (:id "ui.select-forward-char" :ko "오른쪽으로 블록 확장" :en "Extend Selection Right" :mode edit
  :keys (:office "S-<right>"))
 (:id "ui.select-backward-char" :ko "왼쪽으로 블록 확장" :en "Extend Selection Left" :mode edit
  :keys (:office "S-<left>"))
 (:id "ui.select-next-line" :ko "아래로 블록 확장" :en "Extend Selection Down" :mode edit
  :keys (:office "S-<down>"))
 (:id "ui.select-previous-line" :ko "위로 블록 확장" :en "Extend Selection Up" :mode edit
  :keys (:office "S-<up>"))
 (:id "ui.select-forward-word" :ko "다음 낱말까지 블록 확장" :en "Extend Selection by Word" :mode edit
  :keys (:office "C-S-<right>"))
 (:id "ui.select-backward-word" :ko "이전 낱말까지 블록 확장" :en "Extend Selection Back by Word" :mode edit
  :keys (:office "C-S-<left>"))
 (:id "ui.select-line-start" :ko "줄 처음까지 블록 확장" :en "Extend Selection to Line Start" :mode edit
  :keys (:office "S-<home>"))
 (:id "ui.select-line-end" :ko "줄 끝까지 블록 확장" :en "Extend Selection to Line End" :mode edit
  :keys (:office "S-<end>"))
 (:id "ui.select-page-down" :ko "한 화면 아래까지 블록 확장" :en "Extend Selection Page Down" :mode edit
  :keys (:office "S-<next>"))
 (:id "ui.select-page-up" :ko "한 화면 위까지 블록 확장" :en "Extend Selection Page Up" :mode edit
  :keys (:office "S-<prior>"))
 (:id "ui.select-document-start" :ko "문서 처음까지 블록 확장" :en "Extend Selection to Start" :mode edit
  :keys (:office "C-S-<home>"))
 (:id "ui.select-document-end" :ko "문서 끝까지 블록 확장" :en "Extend Selection to End" :mode edit
  :keys (:office "C-S-<end>"))
 (:id "ui.select-word" :ko "낱말 선택" :en "Select Word" :mode edit
  :keys (:emacs "M-@")
  :context (text))
 (:id "ui.select-paragraph" :ko "문단 선택" :en "Select Paragraph" :mode edit
  :keys (:emacs "M-h")
  :context (paragraph))
 (:id "ui.cancel-selection" :ko "블록 해제" :en "Cancel Selection" :mode edit
  :keys (:emacs "C-g" :office "<escape>"))

 ;;; ---------------------------------------------------------------- ui: typing and deletion (edit mode)
 (:id "ui.newline" :ko "문단 나누기" :en "New Paragraph" :mode edit
  :keys (:emacs "RET" :office "<return>"))
 (:id "ui.line-break" :ko "줄 나누기" :en "Line Break" :mode edit
  :keys (:office "S-<return>"))
 (:id "ui.delete-backward" :ko "앞 글자 지우기" :en "Delete Backward" :mode edit
  :keys (:office "<backspace>"))
 (:id "ui.delete-forward" :ko "뒤 글자 지우기" :en "Delete Forward" :mode edit
  :keys (:emacs "C-d" :office "<delete>")
  :evil (:normal "x"))

 ;;; ---------------------------------------------------------------- ui: tables (Tab traversal, F5 cell block)
 (:id "ui.table-next-cell" :ko "다음 셀로" :en "Next Cell" :mode edit
  :keys (:office "<tab>")
  :context (table-cell))
 (:id "ui.table-previous-cell" :ko "이전 셀로" :en "Previous Cell" :mode edit
  :keys (:office "<backtab>")
  :context (table-cell))
 (:id "ui.cell-block" :ko "셀 블록" :en "Cell Block" :mode edit
  :keys (:office "<f5>" :hancom "<f5>")
  :evil (:normal "g C-v")
  :context (table-cell)
  :embark (office-table-cell))
 )
