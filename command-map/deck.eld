;; Command map for PPTX presentation mode (engine storytold/deckcraft).  -*- lisp-data -*-
;; Engine catalog: engines/deck.json (storytold/deckcraft @ 463487f03a42).
;; Schema and key conventions: CONVENTIONS.md.  Grouped by ribbon tab.
(

 ;; ---- File (파일)
 (:id "file.new"
  :ko "새 프레젠테이션"
  :keys (:mac "s-n" :cua "C-n")
  :mode both)
 (:id "file.templates" :hidden "data query behind the file.new template picker")
 (:id "file.open"
  :ko "열기"
  :keys (:mac "s-o" :cua "C-o")
  :mode both)
 (:id "file.adopt" :hidden "adapter-internal: opens a file staged in the background")
 (:id "file.openBytes" :hidden "adapter-internal: loads bytes; Emacs opens files by path")
 (:id "file.save"
  :ko "저장"
  :keys (:emacs "C-x C-s" :mac "s-s" :cua "C-s")
  :mode both)
 (:id "file.saveAs"
  :ko "다른 이름으로 저장"
  :keys (:emacs "C-x C-w" :mac "s-S" :cua "<f12>")
  :mode both)
 (:id "file.saveTemplate"
  :ko "서식 파일로 저장"
  :mode both)
 (:id "file.saveBytes" :hidden "adapter-internal: serialises to bytes for the host")
 (:id "file.export"
  :ko "내보내기"
  :mode both)
 (:id "ui.print" :ko "인쇄" :en "Print…" :menu ("File") :keys (:mac "s-p") :mode both)
 (:id "ui.print-preview" :ko "인쇄 미리 보기" :en "Print Preview" :menu ("File") :mode both)
 (:id "file.info"
  :ko "정보"
  :mode both)
 (:id "file.render" :hidden "render primitive used by the display layer")
 (:id "slide.colorAt" :hidden "pixel query used by the eyedropper in colour dialogs")
 (:id "file.close"
  :ko "닫기"
  :keys (:mac "s-w" :cua "C-w")
  :mode both)
 (:id "file.properties"
  :ko "속성"
  :mode both)
 (:id "file.recovery.save" :hidden "run by the deck's own idle timer, because Emacs auto-save stays off in office-reader buffers")
 (:id "file.recovery.list" :hidden "data query behind file.recovery.open")
 (:id "file.recovery.open"
  :ko "저장되지 않은 프레젠테이션 복구"
  :menu ("File" "Info")
  :mode both)
 (:id "file.recovery.discard"
  :ko "복구된 프레젠테이션 삭제"
  :menu ("File" "Info")
  :mode both)
 (:id "file.revert"
  :ko "마지막으로 저장한 상태로 되돌리기"
  :menu ("File")
  :keys (:emacs "C-x x g")
  :mode edit)
 (:id "window.next"
  :ko "다음 창"
  :keys (:mac "s-`" :cua "C-<f6>")
  :mode both)

 ;; ---- Edit and Home > Clipboard (편집, 홈 > 클립보드)
 (:id "edit.undo"
  :ko "실행 취소"
  :keys (:emacs "C-/" :mac "s-z" :cua "C-z")
  :evil (:normal "u")
  :strip t
  :mode edit)
 (:id "edit.redo"
  :ko "다시 실행"
  :keys (:emacs "C-?" :mac "s-y" :cua "C-y")
  :evil (:normal "C-r")
  :strip t
  :mode edit)
 (:id "edit.cut"
  :ko "잘라내기"
  :keys (:emacs "C-w" :mac "s-x" :cua "C-x")
  :evil (:normal "d d" :visual "d")
  :context (shape placeholder picture chart smartart media group connector table text-in-shape notes slide-thumbnail table-cell)
  :embark (office-shape office-picture office-chart office-table office-text-range office-slide office-table-cell)
  :mode edit)
 (:id "edit.copy"
  :ko "복사"
  :keys (:emacs "M-w" :mac "s-c" :cua "C-c")
  :evil (:normal "y y" :visual "y")
  :context (shape placeholder picture chart smartart media group connector table text-in-shape notes slide-thumbnail table-cell)
  :embark (office-shape office-picture office-chart office-table office-text-range office-slide office-table-cell)
  :mode both)
 (:id "edit.paste"
  :ko "붙여넣기"
  :keys (:emacs "C-y" :mac "s-v" :cua "C-v")
  :evil (:normal "p")
  :context (shape placeholder picture chart smartart media group connector table text-in-shape notes slide-thumbnail table-cell slide-canvas)
  :embark (office-shape office-picture office-chart office-table office-text-range office-slide office-table-cell)
  :strip t
  :mode edit)
 (:id "edit.pasteSpecial"
  :ko "선택하여 붙여넣기"
  :keys (:cua "C-M-v")
  :context (slide-canvas text-in-shape)
  :embark (office-slide office-text-range)
  :mode edit)
 (:id "edit.pasteText"
  :ko "붙여넣기 및 서식 일치"
  :keys (:mac "M-s-V")
  :context (text-in-shape notes)
  :embark (office-text-range)
  :mode edit)
 (:id "edit.duplicate"
  :ko "복제"
  :keys (:mac "s-d" :cua "C-d")
  :evil (:normal "g d")
  :mode edit)
 (:id "edit.delete"
  :ko "삭제"
  :keys (:office "<delete>")
  :evil (:normal "x")
  :mode edit)
 (:id "edit.selectAll"
  :ko "모두 선택"
  :keys (:emacs "C-x h" :mac "s-a" :cua "C-a")
  :mode both)
 (:id "edit.deselect"
  :ko "선택 해제"
  :keys (:office "<escape>")
  :mode both)
 (:id "edit.select"
  :ko "개체 선택"
  :menu ("Home" "Editing" "Select")
  :mode edit)

 ;; ---- Home > Slides (홈 > 슬라이드)
 (:id "slide.new"
  :ko "새 슬라이드"
  :keys (:emacs "C-c C-m" :mac "s-N" :cua "C-m")
  :evil (:normal "g n")
  :context (slide-thumbnail)
  :embark (office-slide)
  :strip t
  :mode edit)
 (:id "slide.duplicate"
  :ko "슬라이드 복제"
  :keys (:emacs "C-c C-d")
  :context (slide-thumbnail)
  :embark (office-slide)
  :mode edit)
 (:id "slide.delete"
  :ko "슬라이드 삭제"
  :keys (:emacs "C-c C-k")
  :context (slide-thumbnail)
  :embark (office-slide)
  :mode edit)
 (:id "slide.move"
  :ko "슬라이드 이동"
  :context (slide-thumbnail)
  :embark (office-slide)
  :mode edit)
 (:id "slide.go" :hidden "superseded by ui.goto-slide, which prompts for the number and calls it")
 (:id "slide.next"
  :ko "다음 슬라이드"
  :keys (:office "<next>")
  :evil (:normal "]" :motion "]")
  :mode both)
 (:id "slide.previous"
  :ko "이전 슬라이드"
  :keys (:office "<prior>")
  :evil (:normal "[" :motion "[")
  :mode both)
 (:id "slide.first"
  :ko "첫 슬라이드"
  :keys (:office "<home>")
  :mode both)
 (:id "slide.last"
  :ko "마지막 슬라이드"
  :keys (:office "<end>")
  :mode both)
 (:id "slide.selectRange" :hidden "driven by Shift+click in the thumbnail pane (office-reader-deck-thumbnails-click)")
 (:id "slide.selectSlides" :hidden "driven by Ctrl/Cmd+click in the thumbnail pane (office-reader-deck-thumbnails-click)")
 (:id "slide.hide"
  :ko "슬라이드 숨기기"
  :context (slide-thumbnail)
  :embark (office-slide)
  :mode edit)
 (:id "slide.layout"
  :ko "레이아웃"
  :context (slide-canvas slide-thumbnail)
  :embark (office-slide)
  :strip t
  :mode edit)
 (:id "slide.reset"
  :ko "다시 설정"
  :context (slide-canvas slide-thumbnail placeholder)
  :embark (office-slide office-shape)
  :mode edit)
 (:id "slide.notes"
  :ko "슬라이드 노트"
  :mode both)
 (:id "slide.rename"
  :ko "슬라이드 이름 바꾸기"
  :context (slide-thumbnail)
  :embark (office-slide)
  :mode edit)
 (:id "section.add"
  :ko "구역 추가"
  :context (slide-thumbnail section)
  :embark (office-slide office-section)
  :mode edit)
 (:id "section.rename"
  :ko "구역 이름 바꾸기"
  :context (section)
  :embark (office-section)
  :mode edit)
 (:id "section.remove"
  :ko "구역 제거"
  :context (section)
  :embark (office-section)
  :mode edit)
 (:id "section.removeAll"
  :ko "모든 구역 제거"
  :context (section)
  :embark (office-section)
  :mode edit)
 (:id "section.move"
  :ko "구역 이동"
  :context (section)
  :embark (office-section)
  :mode edit)
 (:id "slide.fromOutline"
  :ko "개요에서 슬라이드"
  :mode edit)
 (:id "slide.reuseList" :hidden "data query behind slide.reuse")
 (:id "slide.reuse"
  :ko "슬라이드 재사용"
  :mode edit)

 ;; ---- Insert (삽입)
 (:id "shape.insert"
  :ko "도형"
  :strip t
  :mode edit)
 (:id "insert.icon"
  :ko "아이콘"
  :mode edit)
 (:id "insert.icons" :hidden "gallery data query behind insert.icon")
 (:id "shape.presets" :hidden "gallery data query behind shape.insert")
 (:id "insert.textBox"
  :ko "텍스트 상자"
  :strip t
  :mode edit)
 (:id "insert.picture"
  :ko "그림 삽입"
  :strip t
  :mode edit)
 (:id "insert.photoAlbum"
  :ko "새 사진 앨범"
  :mode edit)
 (:id "insert.photoAlbumEdit"
  :ko "사진 앨범 편집"
  :mode edit)
 (:id "insert.table"
  :ko "표"
  :strip t
  :mode edit)
 (:id "insert.chart"
  :ko "차트"
  :mode edit)
 (:id "insert.audio"
  :ko "오디오"
  :mode edit)
 (:id "insert.video"
  :ko "비디오"
  :mode edit)
 (:id "insert.wordArt"
  :ko "WordArt"
  :mode edit)
 (:id "insert.slideNumber"
  :ko "슬라이드 번호"
  :mode edit)
 (:id "insert.dateTime"
  :ko "날짜 및 시간"
  :mode edit)
 (:id "insert.symbol"
  :ko "기호"
  :mode edit)
 (:id "shape.action"
  :ko "실행"
  :context (shape picture)
  :embark (office-shape office-picture)
  :mode edit)
 (:id "insert.hyperlink"
  :ko "링크"
  :keys (:mac "s-k" :cua "C-k")
  :context (shape placeholder picture chart smartart media group text-in-shape notes hyperlink)
  :embark (office-shape office-picture office-chart office-text-range office-hyperlink)
  :mode edit)
 (:id "insert.smartArt"
  :ko "SmartArt"
  :mode edit)
 (:id "insert.actionButton"
  :ko "실행 단추"
  :mode edit)
 (:id "insert.zoom"
  :ko "확대/축소"
  :mode edit)

 ;; ---- Chart Design (차트 디자인)
 (:id "chart.type"
  :ko "차트 종류 변경"
  :context (chart)
  :embark (office-chart)
  :mode edit)
 (:id "chart.data"
  :ko "데이터 편집"
  :context (chart)
  :embark (office-chart)
  :mode edit)
 (:id "chart.options"
  :ko "차트 요소"
  :context (chart)
  :embark (office-chart)
  :mode edit)

 ;; ---- SmartArt Design (SmartArt 디자인)
 (:id "smartArt.nodes"
  :ko "텍스트 창"
  :context (smartart)
  :embark (office-shape)
  :mode both)
 (:id "smartArt.setNodes"
  :ko "SmartArt 텍스트 편집"
  :context (smartart)
  :embark (office-shape)
  :mode edit)
 (:id "smartArt.addNode"
  :ko "도형 추가"
  :context (smartart)
  :embark (office-shape)
  :mode edit)
 (:id "smartArt.removeNode"
  :ko "도형 삭제"
  :context (smartart)
  :embark (office-shape)
  :mode edit)
 (:id "smartArt.promote"
  :ko "수준 올리기"
  :context (smartart)
  :embark (office-shape)
  :mode edit)
 (:id "smartArt.demote"
  :ko "수준 내리기"
  :context (smartart)
  :embark (office-shape)
  :mode edit)
 (:id "smartArt.layout"
  :ko "레이아웃 변경"
  :context (smartart)
  :embark (office-shape)
  :mode edit)
 (:id "smartArt.fromText"
  :ko "SmartArt 그래픽으로 변환"
  :context (text-in-shape placeholder)
  :embark (office-text-range office-shape)
  :mode edit)
 (:id "smartArt.toText"
  :ko "텍스트로 변환"
  :context (smartart)
  :embark (office-shape)
  :mode edit)
 (:id "smartArt.toShapes"
  :ko "도형으로 변환"
  :context (smartart)
  :embark (office-shape)
  :mode edit)
 (:id "smartArt.picture"
  :ko "SmartArt에 그림 삽입"
  :context (smartart)
  :embark (office-shape)
  :mode edit)
 (:id "smartArt.style"
  :ko "SmartArt 스타일"
  :context (smartart)
  :embark (office-shape)
  :mode edit)
 (:id "smartArt.colors"
  :ko "색 변경"
  :context (smartart)
  :embark (office-shape)
  :mode edit)

 ;; ---- Shape Format (도형 서식)
 (:id "shape.connect"
  :ko "도형 연결"
  :context (connector)
  :embark (office-shape)
  :mode edit)
 (:id "shape.freeform"
  :ko "자유형"
  :mode edit)
 (:id "draw.inkToShape"
  :ko "잉크를 도형으로"
  :mode edit)
 (:id "shape.sites" :hidden "connection-site query used while dragging connectors")
 (:id "shape.move" :hidden "driven by mouse drag and the ui.nudge-* rows")
 (:id "shape.resize"
  :ko "크기"
  :mode edit)
 (:id "shape.setBounds" :hidden "driven by dragging resize handles; dialog is shape.sizePosition")
 (:id "shape.rotate"
  :ko "회전"
  :mode edit)
 (:id "shape.sizePosition"
  :ko "크기 및 위치"
  :context (shape placeholder picture chart smartart media group connector table)
  :embark (office-shape office-picture office-chart office-table)
  :mode edit)
 (:id "shape.flip"
  :ko "대칭"
  :mode edit)
 (:id "shape.adjust" :hidden "driven by dragging the yellow adjustment handle")
 (:id "shape.change"
  :ko "도형 모양 변경"
  :context (shape)
  :embark (office-shape)
  :mode edit)
 (:id "shape.smoothCorners"
  :ko "모서리 둥글게"
  :mode edit)
 (:id "shape.fill"
  :ko "도형 채우기"
  :context (shape placeholder)
  :embark (office-shape)
  :mode edit)
 (:id "shape.line"
  :ko "도형 윤곽선"
  :context (shape placeholder connector)
  :embark (office-shape)
  :mode edit)
 (:id "shape.effects"
  :ko "도형 효과"
  :mode edit)
 (:id "shape.quickStyle"
  :ko "빠른 스타일"
  :context (shape)
  :embark (office-shape)
  :mode edit)
 (:id "shape.altText"
  :ko "대체 텍스트"
  :context (shape placeholder picture chart smartart media group table)
  :embark (office-shape office-picture office-chart office-table)
  :mode edit)
 (:id "shape.setDefault"
  :ko "기본 도형으로 설정"
  :context (shape connector)
  :embark (office-shape)
  :mode edit)
 (:id "shape.merge"
  :ko "도형 병합"
  :mode edit)
 (:id "shape.editPoints"
  :ko "점 편집"
  :context (shape)
  :embark (office-shape)
  :mode edit)
 (:id "shape.points" :hidden "data query behind the Edit Points overlay")
 (:id "shape.movePoint" :hidden "driven by dragging a point in Edit Points")
 (:id "shape.addPoint"
  :ko "점 추가"
  :context (shape)
  :embark (office-shape)
  :mode edit)
 (:id "shape.pointType"
  :ko "점 유형"
  :context (shape)
  :embark (office-shape)
  :mode edit)
 (:id "shape.moveHandle" :hidden "driven by dragging a Bezier handle in Edit Points")
 (:id "shape.deletePoint"
  :ko "점 삭제"
  :context (shape)
  :embark (office-shape)
  :mode edit)
 (:id "shape.deleteSegment"
  :ko "세그먼트 삭제"
  :context (shape)
  :embark (office-shape)
  :mode edit)
 (:id "shape.segmentType"
  :ko "세그먼트 유형"
  :context (shape)
  :embark (office-shape)
  :mode edit)
 (:id "shape.openPath"
  :ko "경로 열기"
  :context (shape)
  :embark (office-shape)
  :mode edit)
 (:id "shape.closePath"
  :ko "경로 닫기"
  :context (shape)
  :embark (office-shape)
  :mode edit)

 ;; ---- Selection Pane (선택 창)
 (:id "shape.rename"
  :ko "이름 바꾸기"
  :mode edit)
 (:id "shape.visible"
  :ko "표시/숨기기"
  :mode edit)
 (:id "shape.lock"
  :ko "잠금"
  :context (shape placeholder picture chart smartart media group connector table)
  :embark (office-shape office-picture office-chart office-table)
  :mode edit)
 (:id "selection.select"
  :ko "선택"
  :mode both)
 (:id "selection.showAll"
  :ko "모두 표시"
  :mode edit)
 (:id "selection.hideAll"
  :ko "모두 숨기기"
  :mode edit)

 ;; ---- Picture Format (그림 서식)
 (:id "picture.crop"
  :ko "자르기"
  :context (picture media)
  :embark (office-picture office-shape)
  :mode edit)
 (:id "picture.adjust"
  :ko "수정"
  :mode edit)
 (:id "picture.reset"
  :ko "그림 원래대로"
  :context (picture)
  :embark (office-picture)
  :mode edit)
 (:id "picture.change"
  :ko "그림 바꾸기"
  :context (picture)
  :embark (office-picture)
  :mode edit)
 (:id "picture.removeBackground"
  :ko "배경 제거"
  :context (picture)
  :embark (office-picture)
  :mode edit)
 (:id "picture.style"
  :ko "그림 스타일"
  :context (picture media)
  :embark (office-picture office-shape)
  :mode edit)
 (:id "picture.styles" :hidden "gallery data query behind picture.style")
 (:id "picture.recolor"
  :ko "다시 칠하기"
  :mode edit)
 (:id "picture.recolors" :hidden "gallery data query behind picture.recolor")
 (:id "picture.transparentColor"
  :ko "투명한 색 설정"
  :mode edit)
 (:id "picture.artisticEffect"
  :ko "꾸밈 효과"
  :mode edit)
 (:id "picture.compress"
  :ko "그림 압축"
  :context (picture)
  :embark (office-picture)
  :mode edit)

 ;; ---- View > Guides (보기 > 안내선)
 (:id "guide.add"
  :ko "안내선 추가"
  :context (slide-canvas)
  :embark (office-slide)
  :mode edit)
 (:id "guide.move" :hidden "driven by dragging a guide")
 (:id "guide.delete"
  :ko "안내선 삭제"
  :menu ("View" "Show" "Guides")
  :mode edit)
 (:id "guide.set"
  :ko "눈금 및 안내선"
  :menu ("View" "Show" "Guides")
  :mode edit)
 (:id "guide.list" :hidden "data query behind the guides drawn over the slide (ui.toggle-guides)")

 ;; ---- Arrange (정렬)
 (:id "arrange.bringToFront"
  :ko "맨 앞으로 가져오기"
  :keys (:mac "s-}")
  :context (shape placeholder picture chart smartart media group connector table)
  :embark (office-shape office-picture office-chart office-table)
  :mode edit)
 (:id "arrange.bringForward"
  :ko "앞으로 가져오기"
  :keys (:mac "s-]")
  :context (shape placeholder picture chart smartart media group connector table)
  :embark (office-shape office-picture office-chart office-table)
  :mode edit)
 (:id "arrange.sendBackward"
  :ko "뒤로 보내기"
  :keys (:mac "s-[")
  :context (shape placeholder picture chart smartart media group connector table)
  :embark (office-shape office-picture office-chart office-table)
  :mode edit)
 (:id "arrange.sendToBack"
  :ko "맨 뒤로 보내기"
  :keys (:mac "s-{")
  :context (shape placeholder picture chart smartart media group connector table)
  :embark (office-shape office-picture office-chart office-table)
  :mode edit)
 (:id "arrange.reorder"
  :ko "개체 순서"
  :mode edit)
 (:id "arrange.group"
  :ko "그룹"
  :keys (:mac "M-s-g" :cua "C-g")
  :evil (:normal "g G")
  :context (shape placeholder picture chart smartart media group connector table)
  :embark (office-shape office-picture office-chart office-table)
  :strip t
  :mode edit)
 (:id "arrange.ungroup"
  :ko "그룹 해제"
  :keys (:mac "M-s-G" :cua "C-S-g")
  :context (group)
  :embark (office-shape)
  :mode edit)
 (:id "arrange.regroup"
  :ko "다시 그룹"
  :keys (:mac "M-s-j")
  :context (shape placeholder picture chart smartart media group connector table)
  :embark (office-shape office-picture office-chart office-table)
  :mode edit)
 (:id "arrange.align"
  :ko "맞춤"
  :strip t
  :mode edit)
 (:id "arrange.distribute"
  :ko "배분"
  :mode edit)
 (:id "arrange.rotateLeft"
  :ko "왼쪽으로 90도 회전"
  :mode edit)
 (:id "arrange.rotateRight"
  :ko "오른쪽으로 90도 회전"
  :mode edit)
 (:id "arrange.flipHorizontal"
  :ko "좌우 대칭"
  :mode edit)
 (:id "arrange.flipVertical"
  :ko "상하 대칭"
  :mode edit)
 (:id "arrange.nudge" :hidden "called by the ui.nudge-* rows (arrows, hjkl)")

 ;; ---- Home > Font (홈 > 글꼴)
 (:id "font.used" :hidden "data query behind font.replace")
 (:id "font.replace"
  :ko "글꼴 바꾸기"
  :mode edit)
 (:id "font.add" :hidden "adapter-internal: registers font files with the engine")
 (:id "font.rescan"
  :ko "설치된 글꼴 다시 검색"
  :mode both)
 (:id "format.bold"
  :ko "굵게"
  :keys (:emacs "C-c C-b" :mac "s-b" :cua "C-b")
  :evil (:normal "g b" :visual "g b")
  :context (text-in-shape notes table-cell)
  :embark (office-text-range office-table-cell)
  :strip t
  :mode edit)
 (:id "format.italic"
  :ko "기울임꼴"
  :keys (:emacs "C-c C-i" :mac "s-i" :cua "C-i")
  :evil (:normal "g i" :visual "g i")
  :context (text-in-shape notes table-cell)
  :embark (office-text-range office-table-cell)
  :strip t
  :mode edit)
 (:id "format.underline"
  :ko "밑줄"
  :keys (:emacs "C-c C-u" :mac "s-u" :cua "C-u")
  :evil (:normal "z u" :visual "z u")
  :context (text-in-shape notes table-cell)
  :embark (office-text-range office-table-cell)
  :strip t
  :mode edit)
 (:id "format.strikethrough"
  :ko "취소선"
  :keys (:mac "s-X")
  :mode edit)
 (:id "format.superscript"
  :ko "위 첨자"
  :keys (:mac "s-+" :cua "C-+")
  :mode edit)
 (:id "format.subscript"
  :ko "아래 첨자"
  :keys (:mac "s-=" :cua "C-=")
  :mode edit)
 (:id "format.font"
  :ko "글꼴"
  :mode edit)
 (:id "format.size"
  :ko "글꼴 크기"
  :mode edit)
 (:id "format.grow"
  :ko "글꼴 크기 크게"
  :keys (:mac "s->" :cua "C->")
  :evil (:normal "z >" :visual "z >")
  :context (text-in-shape notes table-cell)
  :embark (office-text-range office-table-cell)
  :strip t
  :mode edit)
 (:id "format.shrink"
  :ko "글꼴 크기 작게"
  :keys (:mac "s-<" :cua "C-<")
  :evil (:normal "z <" :visual "z <")
  :context (text-in-shape notes table-cell)
  :embark (office-text-range office-table-cell)
  :strip t
  :mode edit)
 (:id "format.color"
  :ko "글꼴 색"
  :context (text-in-shape notes table-cell)
  :embark (office-text-range office-table-cell)
  :strip t
  :mode edit)
 (:id "format.textTransparency"
  :ko "텍스트 투명도"
  :mode edit)
 (:id "format.language"
  :ko "언어"
  :mode edit)
 (:id "format.languageAll"
  :ko "모든 텍스트 언어"
  :mode edit)
 (:id "format.highlight"
  :ko "텍스트 강조 색"
  :mode edit)
 (:id "format.case"
  :ko "대/소문자 바꾸기"
  :keys (:office "S-<f3>")
  :mode edit)
 (:id "format.caps"
  :ko "대문자"
  :menu ("Home" "Font")
  :mode edit)
 (:id "format.spacing"
  :ko "문자 간격"
  :mode edit)
 (:id "format.clear"
  :ko "모든 서식 지우기"
  :keys (:mac "s-SPC" :cua "C-SPC")
  :mode edit)
 (:id "format.fontDialog"
  :ko "글꼴…"
  :keys (:mac "s-t" :cua "C-t")
  :context (text-in-shape placeholder shape notes table-cell)
  :embark (office-text-range office-shape office-table-cell)
  :mode edit)
 (:id "format.textShadow"
  :ko "텍스트 그림자"
  :mode edit)
 (:id "format.textOutline"
  :ko "텍스트 윤곽선"
  :mode edit)
 (:id "format.textWarp"
  :ko "변환"
  :mode edit)

 ;; ---- Home > Paragraph (홈 > 단락)
 (:id "format.align"
  :ko "맞춤"
  :mode edit)
 (:id "format.rtl"
  :ko "오른쪽에서 왼쪽 텍스트 방향"
  :mode edit)
 (:id "format.alignLeft"
  :ko "텍스트 왼쪽 맞춤"
  :keys (:mac "s-l" :cua "C-l")
  :context (text-in-shape notes table-cell)
  :embark (office-text-range office-table-cell)
  :strip t
  :mode edit)
 (:id "format.alignCenter"
  :ko "가운데 맞춤"
  :keys (:mac "s-e" :cua "C-e")
  :context (text-in-shape notes table-cell)
  :embark (office-text-range office-table-cell)
  :strip t
  :mode edit)
 (:id "format.alignRight"
  :ko "텍스트 오른쪽 맞춤"
  :keys (:mac "s-r" :cua "C-r")
  :context (text-in-shape notes table-cell)
  :embark (office-text-range office-table-cell)
  :strip t
  :mode edit)
 (:id "format.justify"
  :ko "양쪽 맞춤"
  :keys (:mac "s-j" :cua "C-j")
  :mode edit)
 (:id "format.bullets"
  :ko "글머리 기호"
  :context (text-in-shape placeholder notes)
  :embark (office-text-range office-shape)
  :strip t
  :mode edit)
 (:id "format.numbering"
  :ko "번호 매기기"
  :context (text-in-shape placeholder notes)
  :embark (office-text-range office-shape)
  :strip t
  :mode edit)
 (:id "format.indent"
  :ko "목록 수준 늘리기"
  :keys (:office "M-S-<right>")
  :evil (:normal "g >")
  :mode edit)
 (:id "format.outdent"
  :ko "목록 수준 줄이기"
  :keys (:office "M-S-<left>")
  :evil (:normal "g <")
  :mode edit)
 (:id "format.lineSpacing"
  :ko "줄 간격"
  :mode edit)
 (:id "format.paragraph"
  :ko "단락 서식"
  :mode edit)
 (:id "format.ruler"
  :ko "눈금자"
  :menu ("View" "Show")
  :mode both)
 (:id "format.paragraphDialog"
  :ko "단락…"
  :context (text-in-shape placeholder shape notes table-cell)
  :embark (office-text-range office-shape office-table-cell)
  :mode edit)
 (:id "format.tabs"
  :ko "탭…"
  :mode edit)
 (:id "format.anchor"
  :ko "텍스트 맞춤"
  :mode edit)
 (:id "format.direction"
  :ko "텍스트 방향"
  :mode edit)
 (:id "format.columns"
  :ko "단"
  :mode edit)
 (:id "format.autofit"
  :ko "자동 맞춤"
  :mode edit)
 (:id "format.wrap"
  :ko "도형의 텍스트 배치"
  :mode edit)
 (:id "format.margins"
  :ko "여백"
  :mode edit)
 (:id "format.painter"
  :ko "서식 복사"
  :keys (:mac "s-C" :cua "C-S-c")
  :mode edit)
 (:id "format.painterApply"
  :ko "서식 붙여넣기"
  :keys (:mac "s-V" :cua "C-S-v")
  :mode edit)
 (:id "format.state" :hidden "query for checked state of menu, strip and transient items")

 ;; ---- Text editing (텍스트 편집)
 (:id "text.edit"
  :ko "텍스트 편집"
  :keys (:office "<f2>")
  :evil (:normal "i")
  :context (shape placeholder)
  :embark (office-shape)
  :mode edit)
 (:id "text.exit"
  :ko "텍스트 편집 끝내기"
  :keys (:emacs "C-c C-c")
  :evil (:insert "<escape>")
  :mode edit)
 (:id "text.autocorrect"
  :ko "자동 고침 옵션"
  :mode edit)
 (:id "text.insert" :hidden "on-page editing input loop (typed text)")
 (:id "text.compose" :hidden "on-page editing input loop (IME preedit)")
 (:id "text.commit" :hidden "on-page editing input loop (IME commit)")
 (:id "text.delete" :hidden "on-page editing input loop (Backspace/Delete in text)")
 (:id "text.deleteSurrounding" :hidden "on-page editing input loop (IME surrounding-text delete)")
 (:id "text.move" :hidden "on-page editing input loop (caret keys)")
 (:id "text.select" :hidden "driven by mouse drag and Shift+caret keys in text")
 (:id "text.selectAll" :hidden "edit.selectAll routes here while editing text")
 (:id "text.selectWord" :hidden "driven by double-click in text")
 (:id "text.selectParagraph" :hidden "driven by triple-click in text")
 (:id "text.set" :hidden "adapter-internal programmatic text access")
 (:id "text.get" :hidden "adapter-internal programmatic text access")
 (:id "text.find"
  :ko "찾기"
  :keys (:emacs "C-s" :mac "s-f" :cua "C-f")
  :evil (:normal "/" :motion "/")
  :mode both)
 (:id "text.replace"
  :ko "바꾸기"
  :keys (:emacs "M-%" :mac "s-H" :cua "C-h")
  :mode edit)

 ;; ---- Design (디자인)
 (:id "design.theme"
  :ko "테마"
  :mode edit)
 (:id "design.browseTheme"
  :ko "테마 찾아보기"
  :mode edit)
 (:id "design.themes" :hidden "gallery data query behind design.theme")
 (:id "design.colors"
  :ko "색"
  :mode edit)
 (:id "design.variant"
  :ko "적용"
  :mode edit)
 (:id "design.variants" :hidden "gallery data query behind design.variant")
 (:id "design.fonts"
  :ko "글꼴 테마"
  :mode edit)
 (:id "design.effects"
  :ko "효과"
  :mode edit)
 (:id "design.background"
  :ko "배경 서식"
  :context (slide-canvas slide-thumbnail)
  :embark (office-slide)
  :mode edit)
 (:id "design.hideBackgroundGraphics"
  :ko "배경 그래픽 숨기기"
  :mode edit)
 (:id "design.slideSize"
  :ko "슬라이드 크기"
  :mode edit)
 (:id "design.headerFooter"
  :ko "머리글/바닥글"
  :mode edit)
 (:id "design.ideas" :hidden "data query behind design.applyIdea")
 (:id "design.applyIdea"
  :ko "디자인 아이디어"
  :mode edit)

 ;; ---- View > Master Views (보기 > 마스터 보기)
 (:id "view.slideMaster"
  :ko "슬라이드 마스터"
  :mode edit)
 (:id "view.handoutMaster"
  :ko "유인물 마스터"
  :mode edit)
 (:id "handout.placeholders"
  :ko "유인물 개체 틀"
  :mode edit)
 (:id "view.notesMaster"
  :ko "슬라이드 노트 마스터"
  :mode edit)
 (:id "notes.placeholders"
  :ko "노트 개체 틀"
  :mode edit)
 (:id "view.closeMaster"
  :ko "마스터 보기 닫기"
  :mode edit)
 (:id "master.insertLayout"
  :ko "레이아웃 삽입"
  :mode edit)
 (:id "master.renameLayout"
  :ko "레이아웃 이름 바꾸기"
  :mode edit)
 (:id "master.deleteLayout"
  :ko "레이아웃 삭제"
  :mode edit)
 (:id "master.insertPlaceholder"
  :ko "개체 틀 삽입"
  :mode edit)
 (:id "master.preserve"
  :ko "유지"
  :mode edit)
 (:id "master.placeholders"
  :ko "레이아웃 개체 틀"
  :mode edit)

 ;; ---- Transitions (전환)
 (:id "transition.set"
  :ko "화면 전환"
  :mode edit)
 (:id "transition.options"
  :ko "효과 옵션"
  :mode edit)
 (:id "transition.timing"
  :ko "타이밍"
  :mode edit)
 (:id "transition.sound"
  :ko "소리"
  :mode edit)
 (:id "transition.applyAll"
  :ko "모두 적용"
  :mode edit)
 (:id "transition.list" :hidden "gallery data query behind transition.set")

 ;; ---- Animations (애니메이션)
 (:id "animation.set"
  :ko "애니메이션 스타일"
  :mode edit)
 (:id "animation.add"
  :ko "애니메이션 추가"
  :mode edit)
 (:id "animation.remove"
  :ko "애니메이션 제거"
  :mode edit)
 (:id "animation.move"
  :ko "순서 바꾸기"
  :mode edit)
 (:id "animation.timing"
  :ko "타이밍"
  :mode edit)
 (:id "animation.options"
  :ko "효과 옵션"
  :mode edit)
 (:id "animation.clear"
  :ko "모든 애니메이션 제거"
  :menu ("Animations" "Animation")
  :mode edit)
 (:id "animation.painter"
  :ko "애니메이션 복사"
  :keys (:office "M-C")
  :mode edit)
 (:id "animation.painterApply"
  :ko "애니메이션 붙여넣기"
  :keys (:office "M-V")
  :mode edit)
 (:id "animation.list" :hidden "gallery data query behind animation.set")
 (:id "animation.get"
  :ko "애니메이션 창"
  :menu ("Animations" "Animation Pane")
  :mode both)

 ;; ---- Table Design / Table Layout (테이블 디자인, 레이아웃)
 (:id "table.insertRowAbove"
  :ko "위에 삽입"
  :context (table table-cell)
  :embark (office-table office-table-cell)
  :mode edit)
 (:id "table.insertRowBelow"
  :ko "아래에 삽입"
  :context (table table-cell)
  :embark (office-table office-table-cell)
  :mode edit)
 (:id "table.insertColumnLeft"
  :ko "왼쪽에 삽입"
  :context (table table-cell)
  :embark (office-table office-table-cell)
  :mode edit)
 (:id "table.insertColumnRight"
  :ko "오른쪽에 삽입"
  :context (table table-cell)
  :embark (office-table office-table-cell)
  :mode edit)
 (:id "table.deleteRow"
  :ko "행 삭제"
  :context (table table-cell)
  :embark (office-table office-table-cell)
  :mode edit)
 (:id "table.deleteColumn"
  :ko "열 삭제"
  :context (table table-cell)
  :embark (office-table office-table-cell)
  :mode edit)
 (:id "table.merge"
  :ko "셀 병합"
  :context (table-cell)
  :embark (office-table-cell)
  :mode edit)
 (:id "table.split"
  :ko "셀 분할"
  :context (table-cell)
  :embark (office-table-cell)
  :mode edit)
 (:id "table.style"
  :ko "표 스타일"
  :context (table)
  :embark (office-table)
  :mode edit)
 (:id "table.options"
  :ko "표 스타일 옵션"
  :mode edit)
 (:id "table.cellFill"
  :ko "음영"
  :context (table-cell)
  :embark (office-table-cell)
  :mode edit)
 (:id "table.borders"
  :ko "테두리"
  :context (table table-cell)
  :embark (office-table office-table-cell)
  :mode edit)
 (:id "table.cellMargins"
  :ko "셀 여백"
  :context (table-cell)
  :embark (office-table-cell)
  :mode edit)
 (:id "table.cellAlign"
  :ko "셀 텍스트 맞춤"
  :context (table-cell)
  :embark (office-table-cell)
  :mode edit)
 (:id "table.distributeRows"
  :ko "행 높이를 같게"
  :context (table table-cell)
  :embark (office-table office-table-cell)
  :mode edit)
 (:id "table.distributeColumns"
  :ko "열 너비를 같게"
  :context (table table-cell)
  :embark (office-table office-table-cell)
  :mode edit)
 (:id "table.columnWidth"
  :ko "너비"
  :context (table-cell)
  :embark (office-table-cell)
  :mode edit)
 (:id "table.rowHeight"
  :ko "높이"
  :context (table-cell)
  :embark (office-table-cell)
  :mode edit)
 (:id "table.drawLine"
  :ko "표 그리기"
  :mode edit)
 (:id "table.eraseLine"
  :ko "지우개"
  :mode edit)
 (:id "table.selectCells" :hidden "driven by drag and Shift+arrows in a table")

 ;; ---- Review (검토)
 (:id "comment.add"
  :ko "새 메모"
  :keys (:mac "M-s-m" :cua "C-M-m")
  :context (slide-canvas slide-thumbnail shape placeholder picture chart smartart media group connector table text-in-shape)
  :embark (office-slide office-shape office-picture office-chart office-table office-text-range)
  :mode edit)
 (:id "comment.reply"
  :ko "회신"
  :context (comment)
  :mode edit)
 (:id "comment.delete"
  :ko "메모 삭제"
  :context (comment)
  :mode edit)
 (:id "comment.resolve"
  :ko "스레드 해결"
  :context (comment)
  :mode edit)
 (:id "comment.list"
  :ko "메모 표시"
  :menu ("Review" "Comments")
  :mode both)
 (:id "comment.next"
  :ko "다음 메모"
  :context (comment)
  :mode both)
 (:id "comment.prev"
  :ko "이전 메모"
  :context (comment)
  :mode both)
 (:id "review.accessibility"
  :ko "접근성 검사"
  :mode both)
 (:id "review.spelling"
  :ko "맞춤법 검사"
  :keys (:emacs "M-$" :office "<f7>")
  :mode edit)
 (:id "review.spellingChange"
  :ko "맞춤법 바꾸기"
  :context (text-in-shape notes table-cell)
  :embark (office-text-range office-table-cell)
  :mode edit)
 (:id "review.addToDictionary"
  :ko "사전에 추가"
  :context (text-in-shape notes table-cell)
  :embark (office-text-range office-table-cell)
  :mode edit)
 (:id "review.dictionary"
  :ko "사용자 지정 사전"
  :mode edit)
 (:id "review.thesaurus"
  :ko "동의어 사전"
  :keys (:office "S-<f7>")
  :context (text-in-shape notes)
  :embark (office-text-range)
  :mode both)
 (:id "review.replaceWord"
  :ko "동의어"
  :context (text-in-shape notes)
  :embark (office-text-range)
  :mode edit)
 (:id "review.compare"
  :ko "비교"
  :mode edit)
 (:id "review.revisions"
  :ko "변경 내용"
  :menu ("Review" "Compare")
  :mode both)
 (:id "review.accept"
  :ko "적용"
  :mode edit)
 (:id "review.reject"
  :ko "적용 안 함"
  :mode edit)
 (:id "review.endCompare"
  :ko "검토 끝내기"
  :mode edit)

 ;; ---- Slide Show (슬라이드 쇼)
 (:id "show.fromStart"
  :ko "처음부터"
  :keys (:mac "S-s-<return>" :office "<f5>")
  :strip t
  :mode both)
 (:id "show.fromCurrent"
  :ko "현재 슬라이드부터"
  :keys (:mac "s-<return>" :office "S-<f5>")
  :mode both)
 (:id "show.setup"
  :ko "슬라이드 쇼 설정"
  :mode edit)
 (:id "show.customShow"
  :ko "사용자 지정 슬라이드 쇼"
  :mode both)

 ;; ---- Playback / Video Format (재생, 비디오 서식)
 (:id "media.options"
  :ko "재생 옵션"
  :context (media)
  :embark (office-shape)
  :mode edit)
 (:id "media.play"
  :ko "재생"
  :keys (:office "M-p")
  :context (media)
  :embark (office-shape)
  :mode both)
 (:id "media.pause"
  :ko "일시 중지"
  :context (media)
  :embark (office-shape)
  :mode both)
 (:id "media.toggle"
  :ko "재생/일시 중지"
  :context (media)
  :embark (office-shape)
  :mode both)
 (:id "media.stop"
  :ko "중지"
  :context (media)
  :embark (office-shape)
  :mode both)
 (:id "media.seek" :hidden "driven by scrubbing the media control bar")
 (:id "media.info" :hidden "data query behind the media control bar")
 (:id "media.posterFrame"
  :ko "포스터 틀"
  :context (media)
  :embark (office-shape)
  :mode edit)
 (:id "media.gifPlay"
  :ko "GIF 재생/일시 중지"
  :context (picture)
  :embark (office-picture)
  :mode both)

 ;; ---- Engine inspection (debug)
 (:id "document.inspect" :hidden "debug: dumps engine presentation JSON")
 (:id "slide.inspect" :hidden "debug: dumps engine slide JSON")
 (:id "slide.actions" :hidden "debug: dumps engine slide action JSON")
 (:id "shape.inspect" :hidden "debug: dumps engine shape JSON")
 (:id "commands.list" :hidden "engine catalog query; the command palette reads the command map")

 ;; ---- ui.* - views and panes
 (:id "ui.toggle-layout"
  :ko "슬라이드 전체 화면/기본 보기 전환"
  :menu ("View" "Presentation Views")
  :keys (:emacs "C-c C-l")
  :evil (:normal "z d" :motion "z d")
  :mode both)
 (:id "ui.properties-pane"
  :ko "속성 창"
  :menu ("View" "Panes")
  :keys (:emacs "C-c C-p")
  :evil (:normal "z p" :motion "z p")
  :mode both)
 (:id "ui.selection-pane"
  :ko "선택 창"
  :menu ("View" "Panes")
  :keys (:emacs "C-c C-s")
  :evil (:normal "z s" :motion "z s")
  :mode both)
 (:id "ui.sorter-view"
  :ko "슬라이드 정렬"
  :menu ("View" "Presentation Views")
  :keys (:emacs "C-c C-v")
  :evil (:normal "z v" :motion "z v")
  :mode both)
 (:id "ui.outline-view"
  :ko "개요 보기"
  :menu ("View" "Presentation Views")
  :keys (:emacs "C-c C-o")
  :evil (:normal "z o" :motion "z o")
  :mode both)
 (:id "ui.toggle-guides"
  :ko "안내선 표시"
  :menu ("View" "Show")
  :mode both)
 (:id "ui.toggle-gridlines"
  :ko "눈금선 표시"
  :menu ("View" "Show")
  :mode both)
 (:id "ui.toggle-rulers"
  :ko "눈금자 표시"
  :menu ("View" "Show")
  :mode both)
 (:id "ui.presenter-view"
  :ko "발표자 보기"
  :menu ("Slide Show")
  :keys (:emacs "M-<f5>" :show "v")
  :mode both)
 (:id "ui.notes-page-view"
  :ko "슬라이드 노트 페이지 보기"
  :menu ("View" "Presentation Views")
  :mode both)
 (:id "ui.focus-thumbnails"
  :ko "슬라이드 축소판 창으로 이동"
  :menu ("View" "Presentation Views")
  :keys (:emacs "C-c C-t")
  :evil (:normal "z t" :motion "o")
  :mode both)
 (:id "ui.focus-notes"
  :ko "슬라이드 노트 창으로 이동"
  :menu ("View" "Presentation Views")
  :keys (:emacs "C-c C-n")
  :evil (:normal "z n" :motion "z n")
  :mode both)
 (:id "ui.next-pane"
  :ko "다음 창 영역"
  :keys (:office "<f6>")
  :mode both)
 (:id "ui.zoom-in"
  :ko "확대"
  :menu ("View" "Zoom")
  :keys (:emacs "C-x C-+")
  :evil (:normal "+" :motion "+")
  :mode both)
 (:id "ui.zoom-out"
  :ko "축소"
  :menu ("View" "Zoom")
  :keys (:emacs "C-x C--")
  :evil (:normal "-" :motion "-")
  :mode both)
 (:id "ui.zoom-fit"
  :ko "창에 맞춤"
  :menu ("View" "Zoom")
  :keys (:emacs "C-x C-0")
  :evil (:normal "z =" :motion "=")
  :mode both)
 (:id "ui.toggle-read-only"
  :ko "읽기 전용/편집 전환"
  :menu ("View")
  :keys (:emacs "C-x C-q")
  :mode both)

 ;; ---- ui.* - slide navigation (doc-view keys; Office keys are on slide.next etc.)
 (:id "ui.next-slide"
  :ko "다음 슬라이드"
  :menu ("View" "Go To")
  :keys (:emacs "n")
  :evil (:motion "J")
  :mode view)
 (:id "ui.prev-slide"
  :ko "이전 슬라이드"
  :menu ("View" "Go To")
  :keys (:emacs "p")
  :evil (:motion "K")
  :mode view)
 (:id "ui.first-slide"
  :ko "첫 슬라이드"
  :menu ("View" "Go To")
  :keys (:emacs "M-<")
  :evil (:normal "g g" :motion "g g")
  :mode both)
 (:id "ui.last-slide"
  :ko "마지막 슬라이드"
  :menu ("View" "Go To")
  :keys (:emacs "M->")
  :evil (:normal "G" :motion "G")
  :mode both)
 (:id "ui.goto-slide"
  :ko "슬라이드로 이동"
  :menu ("View" "Go To")
  :keys (:emacs "M-g g")
  :evil (:normal "g s" :motion "g s")
  :mode both)

 ;; ---- ui.* - selected shape (Tab cycles, arrows/hjkl nudge; no selection: arrows change slide)
 (:id "ui.select-next-shape"
  :ko "다음 개체 선택"
  :keys (:office "<tab>")
  :evil (:normal "<tab>")
  :mode edit)
 (:id "ui.select-prev-shape"
  :ko "이전 개체 선택"
  :keys (:office "<backtab>")
  :evil (:normal "<backtab>")
  :mode edit)
 (:id "ui.next-placeholder"
  :ko "다음 개체 틀로 이동"
  :keys (:office "C-<return>")
  :mode edit)
 (:id "ui.nudge-left"
  :ko "왼쪽으로 조금 이동"
  :keys (:office "<left>")
  :evil (:normal "h")
  :mode edit)
 (:id "ui.nudge-fine-left"
  :ko "왼쪽으로 미세 이동"
  :keys (:office "C-<left>")
  :evil (:normal "H")
  :mode edit)
 (:id "ui.nudge-right"
  :ko "오른쪽으로 조금 이동"
  :keys (:office "<right>")
  :evil (:normal "l")
  :mode edit)
 (:id "ui.nudge-fine-right"
  :ko "오른쪽으로 미세 이동"
  :keys (:office "C-<right>")
  :evil (:normal "L")
  :mode edit)
 (:id "ui.nudge-up"
  :ko "위쪽으로 조금 이동"
  :keys (:office "<up>")
  :evil (:normal "k")
  :mode edit)
 (:id "ui.nudge-fine-up"
  :ko "위쪽으로 미세 이동"
  :keys (:office "C-<up>")
  :evil (:normal "K")
  :mode edit)
 (:id "ui.nudge-down"
  :ko "아래쪽으로 조금 이동"
  :keys (:office "<down>")
  :evil (:normal "j")
  :mode edit)
 (:id "ui.nudge-fine-down"
  :ko "아래쪽으로 미세 이동"
  :keys (:office "C-<down>")
  :evil (:normal "J")
  :mode edit)

 ;; ---- ui.* - command surfaces and undo history
 (:id "ui.command-palette"
  :ko "명령 검색"
  :keys (:emacs "C-c SPC" :cua "M-q")
  :evil (:normal "g :" :motion "g :")
  :mode both)
 (:id "ui.ribbon"
  :ko "리본 메뉴"
  :keys (:emacs "C-c .")
  :evil (:normal "g ?" :motion "?")
  :mode both)
 (:id "ui.context-menu"
  :ko "바로 가기 메뉴"
  :keys (:emacs "<menu>" :office "S-<f10>")
  :evil (:normal "g m" :motion "g m")
  :mode both)
 (:id "ui.undo-history"
  :ko "실행 취소 기록"
  :menu ("Edit")
  :keys (:emacs "C-c C-/")
  :evil (:normal "g -")
  :mode edit)

 ;; ---- ui.show-* - slide show mode: own keymap (`:show' layer), PowerPoint keys.
 ;; Digits typed before RET form the slide number (PowerPoint number+Enter).
 (:id "ui.show-next"
  :ko "다음 (슬라이드 쇼)"
  :menu ("Slide Show")
  :keys (:show ("SPC" "n" "N" "RET" "<right>" "<down>" "<next>" "<mouse-1>" "<wheel-down>"))
  :mode view)
 (:id "ui.show-prev"
  :ko "이전 (슬라이드 쇼)"
  :menu ("Slide Show")
  :keys (:show ("DEL" "p" "P" "<backspace>" "<left>" "<up>" "<prior>" "<wheel-up>"))
  :mode view)
 (:id "ui.show-first"
  :ko "첫 슬라이드 (슬라이드 쇼)"
  :menu ("Slide Show")
  :keys (:show "<home>")
  :mode view)
 (:id "ui.show-last"
  :ko "마지막 슬라이드 (슬라이드 쇼)"
  :menu ("Slide Show")
  :keys (:show "<end>")
  :mode view)
 (:id "ui.show-black"
  :ko "검은 화면"
  :menu ("Slide Show")
  :keys (:show ("b" "B" "."))
  :mode view)
 (:id "ui.show-white"
  :ko "흰 화면"
  :menu ("Slide Show")
  :keys (:show ("w" "W" ","))
  :mode view)
 (:id "ui.show-goto"
  :ko "슬라이드로 이동 (번호+Enter)"
  :menu ("Slide Show")
  :keys (:show ("0" "1" "2" "3" "4" "5" "6" "7" "8" "9"))
  :mode view)
 (:id "ui.show-all-slides"
  :ko "모든 슬라이드 보기"
  :menu ("Slide Show")
  :keys (:show ("-" "g" "G"))
  :mode view)
 (:id "ui.show-pen"
  :ko "펜"
  :menu ("Slide Show")
  :keys (:show "C-p")
  :mode view)
 (:id "ui.show-highlighter"
  :ko "형광펜"
  :menu ("Slide Show")
  :keys (:show "H")
  :mode view)
 (:id "ui.show-laser"
  :ko "레이저 포인터"
  :menu ("Slide Show")
  :keys (:show "C-l")
  :mode view)
 (:id "ui.show-eraser"
  :ko "지우개"
  :menu ("Slide Show")
  :keys (:show "C-e")
  :mode view)
 (:id "ui.show-erase-all"
  :ko "슬라이드의 잉크 모두 지우기"
  :menu ("Slide Show")
  :keys (:show ("e" "E"))
  :mode view)
 (:id "ui.show-zoom-in"
  :ko "확대 (슬라이드 쇼)"
  :menu ("Slide Show")
  :keys (:show ("+" "="))
  :mode view)
 (:id "ui.show-zoom-reset"
  :ko "전체 슬라이드 보기"
  :menu ("Slide Show")
  :keys (:show "z")
  :mode view)
 (:id "ui.show-pointer"
  :ko "화살표 포인터"
  :menu ("Slide Show")
  :keys (:show "C-a")
  :mode view)
 (:id "ui.show-end"
  :ko "쇼 마침"
  :menu ("Slide Show")
  :keys (:show ("<escape>" "q"))
  :mode view)
)
