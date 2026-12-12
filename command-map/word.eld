;; Command map for the DOCX word-processor mode (engine: storytold/wordcraft).  -*- lisp-data -*-
;; Schema and key/Evil conventions: command-map/CONVENTIONS.md.
;; Engine catalog: command-map/engines/word.json (every id appears once).
;; Shift-extended caret moves (S-<arrow>, C-S-<arrow>, S-<home> ...) reach the caret.*
;; rows through Emacs shift-translation: the adapter commands use (interactive "^")
;; and pass {"extend": true} when `this-command-keys-shift-translated` is set.
;; Evil operators d/c/y + motion (dd, dw, yy ...) act on engine ranges through the
;; operator adapter, not through rows of this map.
(
;; ---- Editing ----
(:id "text.insert" :hidden "driven by self-insert typing and IME commit, not a menu command")
(:id "text.newParagraph" :ko "새 단락"
 :keys (:emacs "RET")
 :mode edit)
(:id "text.lineBreak" :ko "줄 바꿈"
 :keys (:office "S-<return>")
 :mode edit)
(:id "text.tab" :ko "탭"
 :keys (:emacs "TAB" :office "<tab>")
 :mode edit)
(:id "text.backTab" :ko "역방향 탭"
 :keys (:office "<backtab>")
 :mode edit)
(:id "text.insertTab" :ko "탭 문자 삽입"
 :keys (:emacs "C-c TAB")
 :mode edit)
(:id "text.backspace" :ko "앞 문자 삭제"
 :keys (:emacs "DEL" :office "<backspace>")
 :evil (:normal "X")
 :mode edit)
(:id "text.delete" :ko "뒤 문자 삭제"
 :keys (:emacs "C-d" :office "<delete>")
 :evil (:normal "x")
 :mode edit)
(:id "text.deleteWordBack" :ko "앞 단어 삭제"
 :keys (:emacs "M-DEL" :mac "M-<backspace>" :cua "C-<backspace>")
 :mode edit)
(:id "text.deleteSentenceBack" :ko "앞 문장 삭제"
 :keys (:mac "S-s-<backspace>" :cua "C-S-<backspace>")
 :mode edit)
(:id "text.deleteWordForward" :ko "다음 단어 삭제"
 :keys (:emacs "M-d" :mac "M-<delete>" :office "C-<delete>")
 :mode edit)
(:id "text.toggleUnicode" :ko "유니코드 문자 전환"
 :mode edit)
(:id "text.typeCode" :ko "문자 코드 입력"
 :mode edit)
(:id "select.column" :ko "세로 블록 선택"
 :keys (:emacs "C-x SPC" :mac "S-s-<f8>" :cua "C-S-<f8>")
 :mode both)
(:id "edit.spike" :ko "스파이크로 잘라내기"
 :keys (:mac "s-<f3>" :cua "C-<f3>")
 :mode edit)
(:id "edit.insertSpike" :ko "스파이크 내용 붙여넣기"
 :keys (:mac "S-s-<f3>" :cua "C-S-<f3>")
 :mode edit)
(:id "select.extend" :ko "선택 영역 확장"
 :keys (:office "<f8>")
 :mode both)
;; ---- Navigation ----
(:id "caret.left" :ko "왼쪽으로 이동"
 :keys (:emacs "C-b" :office "<left>")
 :evil (:normal "h")
 :mode edit)
(:id "caret.right" :ko "오른쪽으로 이동"
 :keys (:emacs "C-f" :office "<right>")
 :evil (:normal "l")
 :mode edit)
(:id "caret.up" :ko "위로 이동"
 :keys (:emacs "C-p" :office "<up>")
 :evil (:normal "k")
 :mode edit)
(:id "caret.down" :ko "아래로 이동"
 :keys (:emacs "C-n" :office "<down>")
 :evil (:normal "j")
 :mode edit)
(:id "caret.wordLeft" :ko "이전 단어로 이동"
 :keys (:emacs "M-b" :mac "M-<left>" :office "C-<left>")
 :evil (:normal "b")
 :mode edit)
(:id "caret.wordRight" :ko "다음 단어로 이동"
 :keys (:emacs "M-f" :mac "M-<right>" :office "C-<right>")
 :evil (:normal "w")
 :mode edit)
(:id "caret.home" :ko "줄 처음으로 이동"
 :keys (:emacs "C-a" :mac "s-<left>" :office "<home>")
 :evil (:normal "0")
 :mode edit)
(:id "caret.end" :ko "줄 끝으로 이동"
 :keys (:emacs "C-e" :mac "s-<right>" :office "<end>")
 :evil (:normal "$")
 :mode edit)
(:id "caret.paraUp" :ko "이전 단락으로 이동"
 :keys (:emacs "M-{" :mac "M-<up>" :office "C-<up>")
 :evil (:normal "{")
 :mode edit)
(:id "caret.paraDown" :ko "다음 단락으로 이동"
 :keys (:emacs "M-}" :mac "M-<down>" :office "C-<down>")
 :evil (:normal "}")
 :mode edit)
(:id "caret.docStart" :ko "문서 처음으로 이동"
 :keys (:emacs "M-<" :mac "s-<up>" :office "C-<home>")
 :evil (:normal "g g")
 :mode edit)
(:id "caret.docEnd" :ko "문서 끝으로 이동"
 :keys (:emacs "M->" :mac "s-<down>" :office "C-<end>")
 :evil (:normal "G")
 :mode edit)
(:id "caret.pageUp" :ko "이전 화면으로 이동"
 :keys (:emacs "M-v" :office "<prior>")
 :evil (:normal "C-b")
 :mode edit)
(:id "caret.pageDown" :ko "다음 화면으로 이동"
 :keys (:emacs "C-v" :office "<next>")
 :evil (:normal "C-f")
 :mode edit)
(:id "caret.set" :hidden "mouse gesture with page coordinates; driven by the canvas mouse handlers")
(:id "select.range" :hidden "mouse gesture with page coordinates; driven by the canvas mouse handlers")
(:id "select.word" :ko "단어 선택"
 :keys (:emacs "M-@")
 :context (spelling-error)
 :embark (office-text-range)
 :mode both)
(:id "select.sentence" :ko "문장 선택"
 :mode both)
(:id "select.paragraph" :ko "단락 선택"
 :keys (:emacs "M-h")
 :context (paragraph list-item)
 :embark (office-text-range)
 :mode both)
(:id "select.dragUnit" :hidden "mouse gesture with page coordinates; driven by the canvas mouse handlers")
(:id "select.line" :ko "줄 선택"
 :mode both)
(:id "select.text" :hidden "scripting API; edit.find covers the user path")
(:id "select.collapse" :ko "선택 취소"
 :keys (:office "<escape>")
 :mode edit)
(:id "edit.goBack" :ko "이전 편집 위치로 이동"
 :keys (:emacs "C-x C-SPC" :mac "M-s-z" :office "S-<f5>" :cua "C-M-z")
 :mode both)
;; ---- Quick Access Toolbar ----
(:id "edit.undo" :ko "실행 취소"
 :keys (:emacs "C-/" :mac "s-z" :cua "C-z")
 :evil (:normal "u")
 :strip t
 :mode both)
(:id "edit.undoTo" :hidden "used by ui.undo-history")
(:id "edit.undoHistory" :hidden "used by ui.undo-history")
(:id "edit.redo" :ko "다시 실행"
 :keys (:emacs "C-?" :mac "s-Z" :cua "C-y")
 :evil (:normal "C-r")
 :strip t
 :mode both)
(:id "edit.repeat" :ko "반복"
 :keys (:emacs "C-x z" :office "<f4>")
 :evil (:normal ".")
 :mode both)
(:id "file.autosave" :ko "자동 저장"
 :mode both)
;; ---- File ----
(:id "view.numeral" :ko "숫자 모양"
 :mode both)
(:id "review.proofing" :ko "입력할 때 자동으로 맞춤법 검사"
 :mode both)
(:id "file.rename" :ko "이름 바꾸기"
 :mode both)
(:id "file.new" :ko "새로 만들기"
 :keys (:mac "s-n" :cua "C-n")
 :mode both)
(:id "file.open" :hidden "superseded by find-file")
(:id "file.save" :ko "저장"
 :keys (:emacs "C-x C-s" :mac "s-s" :office "S-<f12>" :cua "C-s")
 :strip t
 :mode both)
(:id "file.saveAs" :ko "다른 이름으로 저장"
 :keys (:emacs "C-x C-w" :mac "s-S" :office "<f12>" :cua "C-S-s")
 :mode both)
(:id "file.encrypt" :ko "암호 설정"
 :mode both)
(:id "file.exportPdf" :ko "PDF로 내보내기"
 :mode both)
(:id "file.exportPng" :ko "PNG로 내보내기"
 :mode both)
(:id "file.strictReport" :hidden "export fidelity diagnostic (test tooling)")
(:id "file.printMarkup" :ko "변경 내용 인쇄"
 :mode both)
(:id "file.printPdf" :ko "PDF로 인쇄"
 :mode both)
(:id "file.print" :ko "인쇄"
 :keys (:mac "s-p" :cua "C-p")
 :mode both)
(:id "file.close" :hidden "superseded by kill-buffer")
(:id "file.properties" :ko "속성"
 :mode edit)
(:id "file.info" :ko "정보"
 :mode both)
(:id "file.setAuthor" :ko "작성자 설정"
 :mode both)
(:id "file.privacyOptions" :ko "개인 정보 옵션"
 :mode edit)
(:id "file.privacy" :ko "개인 정보"
 :mode both)
(:id "file.options" :ko "옵션"
 :mode both)
(:id "text.overtype" :ko "겹쳐쓰기"
 :keys (:office "<insert>")
 :mode both)
(:id "proof.packs" :ko "언어 팩"
 :mode both)
(:id "proof.installPack" :ko "언어 팩 설치"
 :mode both)
(:id "proof.removePack" :ko "언어 팩 제거"
 :mode both)
(:id "defaults.reset" :ko "기본 서식 초기화"
 :mode both)
(:id "tools.autocorrect" :ko "자동 고침 옵션"
 :mode both)
(:id "tools.customizeKeyboard" :hidden "superseded by Emacs keymaps generated from this map")
(:id "tools.customizeRibbon" :hidden "superseded by menus generated from this map")
(:id "file.inspect" :ko "문서 검사"
 :mode edit)
(:id "file.protect" :ko "문서 보호"
 :mode edit)
(:id "file.versions" :ko "버전 기록"
 :mode both)
(:id "file.recover" :ko "저장되지 않은 문서 복구"
 :mode both)
(:id "file.newFromTemplate" :ko "서식 파일에서 새로 만들기"
 :mode both)
(:id "file.saveTemplate" :ko "서식 파일로 저장"
 :mode both)
(:id "file.compatibility" :ko "호환 모드"
 :mode both)
(:id "file.share" :ko "공유"
 :mode both)
(:id "review.language.preferred" :ko "기본 언어로 설정"
 :mode both)
(:id "file.listTemplates" :hidden "data query used by the adapter, not a user command")
;; ---- Home ----
(:id "select.all" :ko "모두 선택"
 :keys (:emacs "C-x h" :mac "s-a" :cua "C-a")
 :mode both)
(:id "edit.cut" :ko "잘라내기"
 :keys (:emacs "C-w" :mac "s-x" :cua "C-x")
 :evil (:visual "d")
 :context (text selection paragraph list-item table table-cell cell-block picture shape text-box chart smartart equation field hyperlink footnote endnote header-footer toc citation caption)
 :embark (office-text-range office-table office-table-cell office-picture office-shape office-field office-hyperlink)
 :mode edit)
(:id "edit.copy" :ko "복사"
 :keys (:emacs "M-w" :mac "s-c" :office "C-<insert>" :cua "C-c")
 :evil (:visual "y")
 :context (text selection paragraph list-item table table-cell cell-block picture shape text-box chart smartart equation field hyperlink footnote endnote header-footer toc citation caption comment)
 :embark (office-text-range office-table office-table-cell office-picture office-shape office-field office-hyperlink office-comment)
 :mode both)
(:id "edit.paste" :ko "붙여넣기"
 :keys (:emacs "C-y" :mac "s-v" :office "S-<insert>" :cua "C-v")
 :evil (:normal "p")
 :context (text selection paragraph list-item table-cell cell-block text-box header-footer footnote endnote caption table)
 :embark (office-text-range office-table-cell office-shape office-table)
 :strip t
 :mode edit)
(:id "edit.pasteNestedTable" :ko "중첩 표로 붙여넣기"
 :context (table-cell)
 :embark (office-table-cell)
 :mode edit)
(:id "edit.pasteText" :ko "텍스트만 유지"
 :keys (:mac "M-s-V" :cua "C-M-S-v")
 :context (text selection paragraph list-item table-cell cell-block text-box header-footer footnote endnote caption)
 :embark (office-text-range office-table-cell office-shape)
 :mode edit)
(:id "edit.pasteMerge" :ko "서식 병합"
 :context (text selection paragraph list-item table-cell cell-block text-box header-footer footnote endnote caption)
 :embark (office-text-range office-table-cell office-shape)
 :mode edit)
(:id "edit.clipboardPane" :ko "클립보드"
 :mode both)
(:id "edit.clipboardItems" :hidden "data query used by the adapter, not a user command")
(:id "edit.pasteClipboardItem" :ko "클립보드 항목 붙여넣기"
 :mode edit)
(:id "edit.pasteAllClipboard" :ko "모두 붙여넣기"
 :mode edit)
(:id "edit.deleteClipboardItem" :ko "클립보드 항목 삭제"
 :mode both)
(:id "edit.clearClipboard" :ko "클립보드 모두 지우기"
 :mode both)
(:id "edit.find" :ko "찾기"
 :keys (:mac "s-f" :cua "C-f")
 :evil (:normal "/" :motion "/")
 :mode both)
(:id "edit.advancedFind" :ko "고급 찾기"
 :mode both)
(:id "edit.findNext" :ko "다음 찾기"
 :keys (:emacs "C-s" :mac "s-g" :office "S-<f4>")
 :evil (:normal "n" :motion "n")
 :mode both)
(:id "edit.findPrevious" :ko "이전 찾기"
 :keys (:emacs "C-r" :mac "s-G")
 :evil (:normal "N" :motion "N")
 :mode both)
(:id "edit.replace" :ko "바꾸기"
 :mode edit)
(:id "edit.findReplace" :ko "찾기 및 바꾸기"
 :keys (:emacs "M-%" :mac "s-h" :cua "C-h")
 :mode both)
(:id "edit.replaceAll" :ko "모두 바꾸기"
 :mode edit)
(:id "edit.goto" :ko "이동"
 :keys (:emacs "M-g g" :mac "M-s-g" :office "<f5>")
 :context (page-thumbnail bookmark)
 :embark (office-page)
 :mode both)
(:id "edit.formatPainter" :ko "서식 복사"
 :context (selection)
 :embark (office-text-range)
 :strip t
 :mode both)
(:id "edit.copyFormat" :ko "서식만 복사"
 :keys (:mac "s-C" :cua "C-S-c")
 :mode both)
(:id "edit.pasteFormat" :ko "서식만 붙여넣기"
 :keys (:mac "s-V" :cua "C-S-v")
 :mode edit)
(:id "edit.pasteSpecial" :ko "선택하여 붙여넣기"
 :keys (:mac "M-s-v" :cua "C-M-v")
 :context (text selection paragraph list-item table-cell cell-block text-box header-footer footnote endnote caption)
 :embark (office-text-range office-table-cell office-shape)
 :mode edit)
(:id "format.bold" :ko "굵게"
 :keys (:emacs "M-o b" :mac "s-b" :cua "C-b")
 :evil (:visual "g b")
 :strip t
 :mode edit)
(:id "format.italic" :ko "기울임꼴"
 :keys (:emacs "M-o i" :mac "s-i")
 :evil (:visual "g i")
 :strip t
 :mode edit)
(:id "format.underline" :ko "밑줄"
 :keys (:emacs "M-o u" :mac "s-u" :cua "C-u")
 :evil (:visual "z u")
 :strip t
 :mode edit)
(:id "format.doubleUnderline" :ko "이중 밑줄"
 :keys (:mac "s-D" :cua "C-S-d")
 :mode edit)
(:id "format.wordUnderline" :ko "단어 단위 밑줄"
 :keys (:mac "s-W" :cua "C-S-w")
 :mode edit)
(:id "format.strikethrough" :ko "취소선"
 :keys (:mac "s-X" :cua "C-S-x")
 :evil (:visual "z x")
 :strip t
 :mode edit)
(:id "format.border" :ko "문자 테두리"
 :mode edit)
(:id "format.doubleStrikethrough" :ko "이중 취소선"
 :mode edit)
(:id "format.subscript" :ko "아래 첨자"
 :keys (:mac "s-=" :cua "C-=")
 :evil (:visual "g -")
 :mode edit)
(:id "format.superscript" :ko "위 첨자"
 :keys (:mac "s-+" :cua "C-+")
 :evil (:visual "g +")
 :mode edit)
(:id "format.allCaps" :ko "모두 대문자"
 :keys (:mac "s-A" :cua "C-S-a")
 :mode edit)
(:id "format.smallCaps" :ko "작은 대문자"
 :keys (:mac "s-K" :cua "C-S-k")
 :mode edit)
(:id "format.hidden" :ko "숨김"
 :keys (:mac "s-H" :cua "C-S-h")
 :mode edit)
(:id "format.outline" :ko "윤곽선"
 :mode edit)
(:id "format.shadow" :ko "그림자"
 :mode edit)
(:id "format.emboss" :ko "양각"
 :mode edit)
(:id "format.engrave" :ko "음각"
 :mode edit)
(:id "format.font" :ko "글꼴"
 :keys (:mac "s-F" :cua "C-S-f")
 :strip t
 :mode edit)
(:id "format.size" :ko "글꼴 크기"
 :keys (:mac "s-P" :cua "C-S-p")
 :strip t
 :mode edit)
(:id "format.growFont" :ko "글꼴 크기 크게"
 :keys (:mac "s->" :cua "C->")
 :evil (:visual "g >")
 :mode edit)
(:id "format.shrinkFont" :ko "글꼴 크기 작게"
 :keys (:mac "s-<" :cua "C-<")
 :evil (:visual "g <")
 :mode edit)
(:id "format.growFont1" :ko "글꼴 크기 1pt 크게"
 :keys (:mac "s-]" :cua "C-]")
 :mode edit)
(:id "format.shrinkFont1" :ko "글꼴 크기 1pt 작게"
 :keys (:mac "s-[")
 :mode edit)
(:id "format.color" :ko "글꼴 색"
 :evil (:visual "z c")
 :strip t
 :mode edit)
(:id "format.underlineColor" :ko "밑줄 색"
 :mode edit)
(:id "format.highlight" :ko "텍스트 강조 색"
 :evil (:visual "g h")
 :strip t
 :mode edit)
(:id "format.shading" :ko "문자 음영"
 :mode edit)
(:id "format.changeCase" :ko "대/소문자 바꾸기"
 :keys (:office "S-<f3>")
 :evil (:visual "~")
 :mode edit)
(:id "format.clear" :ko "모든 서식 지우기"
 :strip t
 :mode edit)
(:id "format.resetChar" :ko "문자 서식 원래대로"
 :keys (:emacs "M-o d" :cua "C-SPC")
 :evil (:visual "z d")
 :mode edit)
(:id "format.spacing" :ko "문자 간격"
 :mode edit)
(:id "format.scale" :ko "장평"
 :mode edit)
(:id "format.position" :ko "문자 위치"
 :mode edit)
(:id "format.emphasisMark" :ko "강조점"
 :mode edit)
(:id "format.charStyle" :ko "문자 스타일"
 :mode edit)
(:id "format.set" :hidden "applied by the Font dialog (format.fontDialog)")
(:id "format.fontDialog" :ko "글꼴…"
 :keys (:mac "s-d" :cua "C-d")
 :context (text selection paragraph list-item table-cell cell-block text-box header-footer footnote endnote caption field hyperlink toc citation)
 :embark (office-text-range office-table-cell office-shape office-field office-hyperlink)
 :mode both)
(:id "format.enclose" :ko "원 문자"
 :mode edit)
(:id "format.state" :hidden "data query used by the adapter, not a user command")
(:id "font.add" :ko "글꼴 추가"
 :mode both)
(:id "font.list" :hidden "data query used by the adapter, not a user command")
(:id "font.remove" :ko "추가한 글꼴 제거"
 :mode both)
(:id "font.loadSystem" :ko "시스템 글꼴 불러오기"
 :mode both)
(:id "format.phonetic" :ko "윗주 달기"
 :mode edit)
(:id "para.alignLeft" :ko "왼쪽 맞춤"
 :keys (:mac "s-l" :cua "C-l")
 :evil (:visual "g [")
 :strip t
 :mode edit)
(:id "para.alignCenter" :ko "가운데 맞춤"
 :keys (:mac "s-e" :cua "C-e")
 :evil (:visual "g |")
 :strip t
 :mode edit)
(:id "para.alignRight" :ko "오른쪽 맞춤"
 :keys (:mac "s-r" :cua "C-r")
 :evil (:visual "g ]")
 :strip t
 :mode edit)
(:id "para.justify" :ko "양쪽 맞춤"
 :keys (:mac "s-j" :cua "C-j")
 :evil (:visual "g =")
 :strip t
 :mode edit)
(:id "para.distribute" :ko "균등 분할"
 :keys (:mac "s-J" :cua "C-S-j")
 :mode edit)
(:id "para.align" :ko "단락 맞춤"
 :mode edit)
(:id "para.rtl" :ko "오른쪽에서 왼쪽 텍스트 방향"
 :mode edit)
(:id "para.ltr" :ko "왼쪽에서 오른쪽 텍스트 방향"
 :mode edit)
(:id "para.indent" :ko "들여쓰기 늘리기"
 :keys (:mac "s-m")
 :evil (:visual ">")
 :context (list-item)
 :embark (office-text-range)
 :strip t
 :mode edit)
(:id "para.outdent" :ko "들여쓰기 줄이기"
 :keys (:mac "s-M" :cua "C-S-m")
 :evil (:visual "<")
 :context (list-item)
 :embark (office-text-range)
 :strip t
 :mode edit)
(:id "para.hangingIndent" :ko "내어쓰기"
 :keys (:mac "s-t" :cua "C-t")
 :mode edit)
(:id "para.removeHanging" :ko "내어쓰기 취소"
 :keys (:mac "s-T" :cua "C-S-t")
 :mode edit)
(:id "para.lineSpacing" :ko "줄 및 단락 간격"
 :context (paragraph)
 :embark (office-text-range)
 :mode edit)
(:id "para.single" :ko "줄 간격 1"
 :keys (:mac "s-1" :cua "C-1")
 :mode edit)
(:id "para.double" :ko "줄 간격 2"
 :keys (:mac "s-2" :cua "C-2")
 :mode edit)
(:id "para.oneAndHalf" :ko "줄 간격 1.5"
 :keys (:mac "s-5" :cua "C-5")
 :mode edit)
(:id "para.addSpaceBefore" :ko "단락 앞에 공백 추가"
 :keys (:mac "s-0" :cua "C-0")
 :mode edit)
(:id "para.removeSpaceAfter" :ko "단락 뒤 공백 제거"
 :mode edit)
(:id "para.reset" :ko "단락 서식 원래대로"
 :keys (:cua "C-q")
 :mode edit)
(:id "para.style" :ko "단락 스타일"
 :mode edit)
(:id "para.normal" :ko "표준"
 :keys (:mac "s-N" :cua "C-S-n")
 :mode edit)
(:id "para.heading1" :ko "제목 1"
 :keys (:mac "M-s-1" :cua "C-M-1")
 :mode edit)
(:id "para.heading2" :ko "제목 2"
 :keys (:mac "M-s-2" :cua "C-M-2")
 :mode edit)
(:id "para.heading3" :ko "제목 3"
 :keys (:mac "M-s-3" :cua "C-M-3")
 :mode edit)
(:id "para.bullets" :ko "글머리 기호"
 :keys (:mac "s-L" :cua "C-S-l")
 :context (paragraph list-item)
 :embark (office-text-range)
 :strip t
 :mode edit)
(:id "para.numbering" :ko "번호 매기기"
 :context (paragraph list-item)
 :embark (office-text-range)
 :strip t
 :mode edit)
(:id "para.multilevel" :ko "다단계 목록"
 :context (list-item)
 :embark (office-text-range)
 :mode edit)
(:id "para.listLevel" :ko "목록 수준 변경"
 :context (list-item)
 :embark (office-text-range)
 :mode edit)
(:id "para.restartNumbering" :ko "1부터 다시 시작"
 :context (list-item)
 :embark (office-text-range)
 :mode edit)
(:id "para.moveUp" :ko "단락 위로 이동"
 :keys (:office "M-S-<up>")
 :context (outline-entry)
 :mode edit)
(:id "para.moveDown" :ko "단락 아래로 이동"
 :keys (:office "M-S-<down>")
 :context (outline-entry)
 :mode edit)
(:id "para.promote" :ko "수준 올리기"
 :keys (:office "M-S-<left>")
 :context (list-item)
 :embark (office-text-range)
 :mode edit)
(:id "para.demote" :ko "수준 내리기"
 :keys (:office "M-S-<right>")
 :context (list-item)
 :embark (office-text-range)
 :mode edit)
(:id "para.shading" :ko "음영"
 :mode edit)
(:id "para.borders" :ko "테두리"
 :mode edit)
(:id "para.sort" :ko "정렬"
 :mode edit)
(:id "para.keepNext" :ko "다음 단락과 함께"
 :mode edit)
(:id "para.keepLines" :ko "현재 단락을 나누지 않음"
 :mode edit)
(:id "para.pageBreakBefore" :ko "단락 앞에서 페이지 나누기"
 :mode edit)
(:id "para.widowControl" :ko "현재 단락의 첫 줄/마지막 줄 분리 방지"
 :mode edit)
(:id "para.asianTypography" :ko "한글 입력 체계"
 :mode edit)
(:id "para.tabs" :ko "탭…"
 :context (paragraph)
 :embark (office-text-range)
 :mode edit)
(:id "para.outlineLevel" :ko "개요 수준"
 :mode edit)
(:id "para.set" :hidden "applied by the Paragraph dialog (para.dialog)")
(:id "para.dialog" :ko "단락…"
 :context (text selection paragraph list-item table-cell cell-block text-box header-footer footnote endnote caption toc)
 :embark (office-text-range office-table-cell office-shape office-field)
 :mode both)
(:id "styles.create" :ko "스타일 만들기"
 :mode edit)
(:id "styles.modify" :ko "스타일 수정"
 :mode edit)
(:id "styles.updateToMatch" :ko "선택 영역과 일치하도록 업데이트"
 :context (selection)
 :embark (office-text-range)
 :mode edit)
(:id "styles.delete" :ko "스타일 삭제"
 :mode edit)
(:id "styles.manage" :ko "스타일 관리"
 :mode both)
(:id "styles.setVisibility" :ko "스타일 표시 여부 설정"
 :mode edit)
(:id "styles.list" :hidden "data query used by the adapter, not a user command")
(:id "styles.pane" :ko "스타일 창"
 :keys (:mac "M-s-S" :cua "C-M-S-s")
 :mode both)
(:id "styles.apply" :ko "스타일 적용"
 :strip t
 :mode both)
(:id "styles.addToGallery" :ko "스타일 갤러리에 추가"
 :mode edit)
(:id "para.convertBreaks" :ko "줄 바꿈을 단락으로 변환"
 :mode edit)
(:id "para.blankBetween" :ko "단락 사이에 빈 줄 넣기"
 :mode edit)
(:id "para.separateParagraphs" :ko "단락 분리"
 :mode edit)
(:id "para.removeBlank" :ko "빈 단락 삭제"
 :mode edit)
(:id "para.trimLeadingSpaces" :ko "줄 앞 공백 제거"
 :mode edit)
(:id "para.removeExtraSpaces" :ko "여분의 공백 제거"
 :mode edit)
(:id "para.spacesToIndent" :ko "공백을 들여쓰기로 변환"
 :mode edit)
(:id "para.indentToSpaces" :ko "들여쓰기를 공백으로 변환"
 :mode edit)
(:id "para.removeLineBreaks" :ko "줄 바꿈 제거"
 :mode edit)
(:id "list.define" :ko "새 다단계 목록 정의"
 :context (list-item)
 :embark (office-text-range)
 :mode edit)
(:id "list.get" :hidden "data query used by the adapter, not a user command")
(:id "list.multilevelPreset" :ko "목록 라이브러리"
 :mode edit)
(:id "styles.inspector" :ko "서식 표시"
 :keys (:office "S-<f1>")
 :mode both)
(:id "styles.inspect" :hidden "data query used by the adapter, not a user command")
(:id "styles.inspectorClear" :ko "스타일 검사기 서식 지우기"
 :mode edit)
(:id "view.marks" :ko "편집 기호 표시/숨기기"
 :keys (:mac "s-8" :cua "C-*")
 :strip t
 :mode both)
(:id "view.stylesPane" :ko "스타일 창 표시"
 :mode both)
(:id "view.stylesPaneDock" :hidden "egui pane docking; display-buffer places side windows")
(:id "insert.horizontalLine" :ko "가로줄"
 :mode edit)
(:id "format.setDefault" :ko "기본값으로 설정(글꼴)"
 :mode edit)
(:id "para.setDefault" :ko "기본값으로 설정(단락)"
 :mode edit)
(:id "styles.setDefault" :ko "기본 스타일로 설정"
 :mode both)
(:id "select.addObject" :hidden "mouse: Ctrl/Shift+click adds an object to the selection")
(:id "select.objects" :ko "개체 선택"
 :context (shape picture text-box)
 :embark (office-shape office-picture)
 :mode both)
(:id "format.textEffects" :ko "텍스트 효과 및 타이포그래피"
 :mode edit)
(:id "para.setNumberingValue" :ko "번호 매기기 값 설정"
 :context (list-item)
 :embark (office-text-range)
 :mode edit)
(:id "para.defineBullet" :ko "새 글머리 기호 정의"
 :context (list-item)
 :embark (office-text-range)
 :mode edit)
(:id "para.defineNumber" :ko "새 번호 서식 정의"
 :context (list-item)
 :embark (office-text-range)
 :mode edit)
(:id "review.editor" :ko "편집기"
 :mode both)
(:id "select.similar" :ko "비슷한 서식의 텍스트 모두 선택"
 :context (selection)
 :embark (office-text-range)
 :mode both)
;; ---- Insert ----
(:id "text.pageBreak" :ko "페이지 나누기"
 :keys (:mac "s-<return>" :office "C-<return>" :cua "C-<return>")
 :mode edit)
(:id "text.nbsp" :ko "줄 바꿈 없는 공백"
 :keys (:emacs "C-x 8 SPC" :mac "S-s-SPC" :cua "C-S-SPC")
 :mode edit)
(:id "text.nbHyphen" :ko "줄 바꿈 없는 하이픈"
 :keys (:mac "s-_" :cua "C-_")
 :mode edit)
(:id "text.optionalHyphen" :ko "선택적 하이픈"
 :keys (:emacs "C-x 8 -" :mac "s--" :cua "C--")
 :mode edit)
(:id "text.emDash" :ko "Em 대시"
 :keys (:emacs "C-x 8 _ M" :mac "M-s--" :cua "C-M--")
 :mode edit)
(:id "text.copyright" :ko "저작권 기호"
 :keys (:emacs "C-x 8 C")
 :mode edit)
(:id "text.registered" :ko "등록 상표 기호"
 :keys (:emacs "C-x 8 R")
 :mode edit)
(:id "text.trademark" :ko "상표 기호"
 :mode edit)
(:id "text.ellipsis" :ko "줄임표"
 :mode edit)
(:id "insert.pageBreak" :ko "페이지 나누기(삽입)"
 :mode edit)
(:id "insert.blankPage" :ko "빈 페이지"
 :context (page-thumbnail)
 :embark (office-page)
 :mode edit)
(:id "insert.coverPage" :ko "표지"
 :mode edit)
(:id "insert.table" :ko "표"
 :strip t
 :mode edit)
(:id "insert.picture" :ko "그림"
 :strip t
 :mode edit)
(:id "insert.icon" :ko "아이콘"
 :mode edit)
(:id "insert.shape" :ko "도형"
 :mode edit)
(:id "insert.textBox" :ko "텍스트 상자"
 :mode edit)
(:id "insert.link" :ko "링크"
 :keys (:mac "s-k" :cua "C-k")
 :evil (:visual "g l")
 :context (text selection picture shape text-box hyperlink)
 :embark (office-text-range office-picture office-shape office-hyperlink)
 :strip t
 :mode edit)
(:id "link.targets" :hidden "data query used by the adapter, not a user command")
(:id "insert.removeLink" :ko "링크 제거"
 :context (hyperlink)
 :embark (office-hyperlink)
 :mode edit)
(:id "insert.bookmark" :ko "책갈피"
 :keys (:mac "S-s-<f5>" :cua "C-S-<f5>")
 :context (selection bookmark)
 :embark (office-text-range)
 :mode edit)
(:id "insert.deleteBookmark" :ko "책갈피 삭제"
 :context (bookmark)
 :mode edit)
(:id "insert.header" :ko "머리글"
 :mode edit)
(:id "insert.footer" :ko "바닥글"
 :mode edit)
(:id "insert.pageNumber" :ko "페이지 번호"
 :context (header-footer)
 :embark (office-text-range)
 :mode edit)
(:id "insert.editHeader" :ko "머리글 편집"
 :context (header-footer)
 :embark (office-text-range)
 :mode both)
(:id "insert.editFooter" :ko "바닥글 편집"
 :context (header-footer)
 :embark (office-text-range)
 :mode both)
(:id "insert.createHeader" :ko "머리글 만들기"
 :mode edit)
(:id "insert.createFooter" :ko "바닥글 만들기"
 :mode edit)
(:id "insert.removeHeader" :ko "머리글 제거"
 :context (header-footer)
 :embark (office-text-range)
 :mode edit)
(:id "insert.removeFooter" :ko "바닥글 제거"
 :context (header-footer)
 :embark (office-text-range)
 :mode edit)
(:id "insert.dateTime" :ko "날짜 및 시간"
 :mode edit)
(:id "insert.symbol" :ko "기호"
 :mode edit)
(:id "insert.field" :ko "필드"
 :keys (:mac "s-<f9>" :cua "C-<f9>")
 :mode edit)
(:id "insert.dateField" :ko "날짜 필드"
 :keys (:office "M-D")
 :mode edit)
(:id "insert.timeField" :ko "시간 필드"
 :keys (:office "M-T")
 :mode edit)
(:id "insert.pageField" :ko "페이지 번호 필드"
 :keys (:office "M-P")
 :context (header-footer)
 :embark (office-text-range)
 :mode edit)
(:id "insert.dropCap" :ko "단락의 첫 문자 장식"
 :mode edit)
(:id "insert.textFromFile" :ko "파일의 텍스트"
 :mode edit)
(:id "insert.equation" :ko "수식"
 :keys (:office "M-=")
 :mode edit)
(:id "layout.pageNumberFormat" :ko "페이지 번호 서식"
 :context (header-footer)
 :embark (office-text-range)
 :mode edit)
(:id "table.fromText" :ko "텍스트를 표로 변환"
 :context (selection)
 :embark (office-text-range)
 :mode edit)
(:id "table.quick" :ko "빠른 표"
 :mode edit)
(:id "table.draw" :ko "표 그리기"
 :mode edit)
(:id "fields.toggleCode" :ko "필드 코드 토글"
 :keys (:office "S-<f9>")
 :context (field toc citation)
 :embark (office-field)
 :mode edit)
(:id "fields.setCode" :ko "필드 편집"
 :context (field)
 :embark (office-field)
 :mode edit)
(:id "fields.unlink" :ko "필드 연결 끊기"
 :keys (:mac "S-s-<f9>" :cua "C-S-<f9>")
 :context (field citation)
 :embark (office-field)
 :mode edit)
(:id "fields.lock" :ko "필드 잠금"
 :keys (:mac "s-<f11>" :cua "C-<f11>")
 :context (field)
 :embark (office-field)
 :mode edit)
(:id "fields.unlock" :ko "필드 잠금 해제"
 :keys (:mac "S-s-<f11>" :cua "C-S-<f11>")
 :context (field)
 :embark (office-field)
 :mode edit)
(:id "fields.next" :ko "다음 필드"
 :keys (:office "M-<f1>")
 :mode both)
(:id "fields.previous" :ko "이전 필드"
 :keys (:office "S-<f11>")
 :mode both)
(:id "fields.selected" :hidden "data query used by the adapter, not a user command")
(:id "insert.crossReference" :ko "상호 참조"
 :context (caption)
 :embark (office-text-range)
 :mode edit)
(:id "insert.smartArt" :ko "SmartArt"
 :mode edit)
(:id "insert.chart" :ko "차트"
 :mode edit)
(:id "insert.canvas" :ko "새 그리기 캔버스"
 :mode edit)
(:id "insert.wordArt" :ko "WordArt"
 :mode edit)
(:id "insert.quickParts" :ko "빠른 문서 요소"
 :mode edit)
(:id "insert.autoText" :ko "상용구"
 :mode edit)
(:id "insert.docProperty" :ko "문서 속성"
 :mode edit)
(:id "insert.signatureLine" :ko "서명란"
 :mode edit)
(:id "insert.object" :ko "개체"
 :mode edit)
(:id "insert.spreadsheet" :ko "Excel 스프레드시트"
 :mode edit)
;; ---- Draw ----
(:id "draw.select" :ko "선택(그리기)"
 :mode both)
(:id "draw.lasso" :hidden "mouse gesture with page coordinates; driven by the canvas mouse handlers")
(:id "draw.lassoMove" :hidden "mouse gesture with page coordinates; driven by the canvas mouse handlers")
(:id "draw.lassoDelete" :ko "선택한 잉크 삭제"
 :mode edit)
(:id "draw.lassoColor" :ko "선택한 잉크 색 변경"
 :mode edit)
(:id "draw.eraser" :ko "지우개"
 :mode both)
(:id "draw.pen" :ko "펜"
 :mode both)
(:id "draw.pencil" :ko "연필"
 :mode both)
(:id "draw.highlighter" :ko "형광펜"
 :mode both)
(:id "draw.addPen" :ko "펜 추가"
 :mode both)
(:id "draw.removePen" :ko "펜 제거"
 :mode both)
(:id "draw.stroke" :hidden "mouse gesture with page coordinates; driven by the canvas mouse handlers")
(:id "draw.erase" :hidden "mouse gesture with page coordinates; driven by the canvas mouse handlers")
(:id "draw.inkToShape" :ko "잉크를 도형으로"
 :mode both)
(:id "draw.convertInk" :ko "도형으로 변환"
 :mode edit)
(:id "draw.replay" :ko "잉크 재생"
 :mode both)
;; ---- Design ----
(:id "design.theme" :ko "테마"
 :mode edit)
(:id "design.themeFonts" :ko "테마 글꼴"
 :mode edit)
(:id "design.themeColors" :ko "테마 색"
 :mode edit)
(:id "design.styleSet" :ko "스타일 집합"
 :mode edit)
(:id "design.paragraphSpacing" :ko "단락 간격(디자인)"
 :mode edit)
(:id "design.scaleFontSizes" :ko "글꼴 크기 비율 조정"
 :mode edit)
(:id "design.watermark" :ko "워터마크"
 :mode edit)
(:id "design.pageColor" :ko "페이지 색"
 :mode edit)
(:id "design.pageBorders" :ko "페이지 테두리"
 :mode edit)
(:id "design.setDefault" :ko "기본값으로 설정(디자인)"
 :mode both)
(:id "design.themes" :hidden "data query used by the adapter, not a user command")
(:id "design.effects" :ko "효과"
 :mode edit)
;; ---- Layout ----
(:id "text.columnBreak" :ko "단 나누기"
 :keys (:mac "S-s-<return>" :office "C-S-<return>" :cua "C-S-<return>")
 :mode edit)
(:id "para.indents" :ko "들여쓰기"
 :mode edit)
(:id "para.spacing" :ko "단락 간격"
 :mode edit)
(:id "layout.margins" :ko "여백"
 :mode edit)
(:id "layout.orientation" :ko "용지 방향"
 :mode edit)
(:id "layout.size" :ko "크기"
 :mode edit)
(:id "layout.columns" :ko "단"
 :mode edit)
(:id "layout.break" :ko "나누기"
 :mode edit)
(:id "layout.lineNumbers" :ko "줄 번호"
 :mode edit)
(:id "layout.hyphenation" :ko "하이픈 넣기"
 :mode edit)
(:id "layout.manualHyphenation" :ko "수동 하이픈 넣기"
 :mode both)
(:id "layout.fitOnePage" :ko "한 페이지 줄이기"
 :mode edit)
(:id "layout.pageSetup" :ko "페이지 설정…"
 :context (page-thumbnail header-footer)
 :embark (office-page office-text-range)
 :mode edit)
(:id "layout.verticalAlign" :ko "세로 맞춤"
 :mode edit)
(:id "layout.sectionRtl" :ko "구역 방향(오른쪽에서 왼쪽)"
 :mode edit)
(:id "layout.textDirection" :ko "텍스트 방향"
 :mode edit)
(:id "layout.documentGrid" :ko "문서 눈금"
 :mode edit)
(:id "layout.section" :ko "구역 설정"
 :mode both)
(:id "layout.setDefault" :ko "기본값으로 설정(페이지 설정)"
 :mode both)
(:id "arrange.rotate" :ko "회전"
 :context (picture shape text-box chart smartart)
 :embark (office-picture office-shape)
 :mode edit)
(:id "arrange.rotation" :ko "회전 각도"
 :mode edit)
(:id "arrange.wrap" :ko "텍스트 줄 바꿈"
 :context (picture shape text-box chart smartart)
 :embark (office-picture office-shape)
 :mode edit)
(:id "arrange.wrapText" :ko "텍스트 배치 방향"
 :mode edit)
(:id "arrange.moveWithText" :ko "텍스트와 함께 이동"
 :mode edit)
(:id "arrange.position" :ko "위치"
 :context (picture shape text-box chart smartart)
 :embark (office-picture office-shape)
 :mode edit)
(:id "arrange.bringForward" :ko "앞으로 가져오기"
 :context (picture shape text-box chart smartart)
 :embark (office-picture office-shape)
 :mode edit)
(:id "arrange.sendBackward" :ko "뒤로 보내기"
 :context (picture shape text-box chart smartart)
 :embark (office-picture office-shape)
 :mode edit)
(:id "arrange.align" :ko "맞춤"
 :mode edit)
(:id "arrange.selectionPane" :ko "선택 창"
 :mode both)
(:id "arrange.bounds" :ko "이동 또는 크기 조정"
 :context (picture shape text-box chart smartart)
 :embark (office-picture office-shape)
 :mode edit)
(:id "arrange.copyTo" :hidden "mouse: Ctrl+drag copy with page coordinates")
(:id "arrange.nudge" :ko "조금씩 이동"
 :mode edit)
(:id "arrange.group" :ko "그룹"
 :context (picture shape text-box)
 :embark (office-picture office-shape)
 :mode edit)
(:id "arrange.ungroup" :ko "그룹 해제"
 :context (shape)
 :embark (office-shape)
 :mode edit)
;; ---- References ----
(:id "references.toc" :ko "목차"
 :mode edit)
(:id "references.updateToc" :ko "목차 업데이트"
 :context (toc)
 :embark (office-field)
 :mode edit)
(:id "references.removeToc" :ko "목차 제거"
 :context (toc)
 :embark (office-field)
 :mode edit)
(:id "references.addText" :ko "텍스트 추가"
 :mode edit)
(:id "references.footnote" :ko "각주 삽입"
 :keys (:mac "M-s-f" :cua "C-M-f")
 :context (text selection)
 :embark (office-text-range)
 :mode edit)
(:id "references.endnote" :ko "미주 삽입"
 :keys (:mac "M-s-e" :cua "C-M-e")
 :mode edit)
(:id "references.convertNotes" :ko "각주/미주 변환"
 :context (footnote endnote)
 :embark (office-text-range)
 :mode edit)
(:id "references.nextFootnote" :ko "다음 각주"
 :context (footnote endnote)
 :embark (office-text-range)
 :mode both)
(:id "references.notes" :ko "각주/미주 표시"
 :context (footnote endnote)
 :embark (office-text-range)
 :mode both)
(:id "references.caption" :ko "캡션 삽입"
 :context (table picture shape chart smartart equation text-box caption)
 :embark (office-table office-picture office-shape office-text-range)
 :mode edit)
(:id "references.updateFields" :ko "필드 업데이트"
 :keys (:office "<f9>")
 :context (field toc citation caption)
 :embark (office-field office-text-range)
 :mode edit)
(:id "references.sources" :ko "원본 관리"
 :context (citation)
 :embark (office-field)
 :mode edit)
(:id "references.citation" :ko "인용 삽입"
 :context (citation)
 :embark (office-field)
 :mode edit)
(:id "references.citationStyle" :ko "인용 스타일"
 :mode edit)
(:id "references.bibliography" :ko "참고 문헌"
 :context (citation)
 :embark (office-field)
 :mode edit)
(:id "references.tableOfFigures" :ko "그림 목차 삽입"
 :mode edit)
(:id "references.updateFigures" :ko "그림 목차 업데이트"
 :context (toc)
 :embark (office-field)
 :mode edit)
(:id "references.markCitation" :ko "인용 표시"
 :mode edit)
(:id "references.tableOfAuthorities" :ko "관련 근거 목차 삽입"
 :mode edit)
(:id "references.updateAuthorities" :ko "관련 근거 목차 업데이트"
 :context (field)
 :embark (office-field)
 :mode edit)
(:id "references.noteOptions" :ko "각주 및 미주 옵션"
 :context (footnote endnote)
 :embark (office-text-range)
 :mode edit)
(:id "references.researcher" :ko "리서처"
 :mode both)
(:id "references.markEntry" :ko "항목 표시"
 :mode edit)
(:id "references.index" :ko "색인 삽입"
 :mode edit)
(:id "references.updateIndex" :ko "색인 업데이트"
 :context (field)
 :embark (office-field)
 :mode edit)
;; ---- Citations ----
(:id "caret.pastCitation" :ko "인용 뒤로 이동"
 :context (citation)
 :embark (office-field)
 :mode edit)
;; ---- Mailings ----
(:id "mailings.start" :ko "편지 병합 시작"
 :mode both)
(:id "mailings.recipients" :ko "받는 사람 선택"
 :mode both)
(:id "mailings.editRecipients" :ko "받는 사람 목록 편집"
 :mode both)
(:id "mailings.filterRecipients" :ko "받는 사람 필터"
 :mode both)
(:id "mailings.sortRecipients" :ko "받는 사람 정렬"
 :mode both)
(:id "mailings.insertField" :ko "병합 필드 삽입"
 :mode edit)
(:id "mailings.addressBlock" :ko "주소 블록"
 :mode edit)
(:id "mailings.greetingLine" :ko "인사말"
 :mode edit)
(:id "mailings.rules" :ko "규칙"
 :mode edit)
(:id "mailings.matchFields" :ko "필드 일치"
 :mode both)
(:id "mailings.highlightFields" :ko "병합 필드 강조 표시"
 :mode both)
(:id "mailings.preview" :ko "결과 미리 보기"
 :mode edit)
(:id "mailings.next" :ko "다음 레코드"
 :mode edit)
(:id "mailings.previous" :ko "이전 레코드"
 :mode edit)
(:id "mailings.first" :ko "첫 레코드"
 :mode edit)
(:id "mailings.last" :ko "마지막 레코드"
 :mode edit)
(:id "mailings.goToRecord" :ko "레코드로 이동"
 :mode edit)
(:id "mailings.findRecipient" :ko "받는 사람 찾기"
 :mode edit)
(:id "mailings.checkErrors" :ko "오류 자동 확인"
 :mode both)
(:id "mailings.finish" :ko "완료 및 병합"
 :mode edit)
(:id "mailings.printDocuments" :ko "문서 인쇄(병합)"
 :mode edit)
(:id "mailings.envelopes" :ko "봉투"
 :mode edit)
(:id "mailings.labels" :ko "레이블"
 :mode edit)
;; ---- Review ----
(:id "view.commentsPane" :ko "메모 창"
 :mode both)
(:id "view.accessibilityPane" :ko "접근성 창"
 :mode both)
(:id "view.altTextPane" :ko "대체 텍스트 창"
 :context (picture shape text-box chart smartart table)
 :embark (office-picture office-shape office-table)
 :mode both)
(:id "review.newComment" :ko "새 메모"
 :keys (:mac "M-s-a" :cua "C-M-m")
 :context (text selection paragraph list-item table-cell cell-block picture shape chart equation hyperlink field caption)
 :embark (office-text-range office-table-cell office-picture office-shape office-hyperlink office-field)
 :strip t
 :mode edit)
(:id "review.reply" :ko "회신"
 :context (comment)
 :embark (office-comment)
 :mode edit)
(:id "review.editComment" :ko "메모 편집"
 :context (comment)
 :embark (office-comment)
 :mode edit)
(:id "review.deleteComment" :ko "메모 삭제"
 :context (comment)
 :embark (office-comment)
 :mode edit)
(:id "review.resolveComment" :ko "메모 해결"
 :context (comment)
 :embark (office-comment)
 :mode edit)
(:id "review.nextComment" :ko "다음 메모"
 :context (comment)
 :embark (office-comment)
 :mode both)
(:id "review.previousComment" :ko "이전 메모"
 :context (comment)
 :embark (office-comment)
 :mode both)
(:id "review.comments" :ko "메모 표시"
 :mode both)
(:id "review.trackChanges" :ko "변경 내용 추적"
 :keys (:mac "s-E" :cua "C-S-e")
 :strip t
 :mode edit)
(:id "review.acceptAll" :ko "모든 변경 내용 적용"
 :mode edit)
(:id "review.rejectAll" :ko "모든 변경 내용 거부"
 :mode edit)
(:id "review.accept" :ko "변경 내용 적용"
 :context (revision)
 :embark (office-revision)
 :mode edit)
(:id "review.reject" :ko "변경 내용 거부"
 :context (revision)
 :embark (office-revision)
 :mode edit)
(:id "review.acceptAndNext" :ko "적용 후 다음으로 이동"
 :context (revision)
 :embark (office-revision)
 :mode edit)
(:id "review.rejectAndNext" :ko "거부 후 다음으로 이동"
 :context (revision)
 :embark (office-revision)
 :mode edit)
(:id "review.nextChange" :ko "다음 변경 내용"
 :context (revision)
 :embark (office-revision)
 :mode both)
(:id "review.previousChange" :ko "이전 변경 내용"
 :context (revision)
 :embark (office-revision)
 :mode both)
(:id "review.markup" :ko "검토할 표시"
 :mode both)
(:id "review.trackingOptions" :ko "변경 내용 추적 옵션"
 :mode both)
(:id "review.wordCount" :ko "단어 개수"
 :mode both)
(:id "review.changes" :ko "검토 창"
 :mode both)
(:id "review.spelling" :ko "맞춤법 및 문법 검사"
 :keys (:emacs "M-$" :mac "M-s-l" :office ("<f7>" "M-<f7>"))
 :context (spelling-error)
 :embark (office-text-range)
 :mode both)
(:id "review.issues" :ko "맞춤법 문제 창"
 :mode both)
(:id "review.suggestions" :hidden "data query used by the adapter, not a user command")
(:id "review.addToDictionary" :ko "사전에 추가"
 :context (spelling-error)
 :embark (office-text-range)
 :mode both)
(:id "review.ignoreAll" :ko "모두 무시"
 :context (spelling-error)
 :embark (office-text-range)
 :mode both)
(:id "review.applySuggestion" :ko "추천 단어로 바꾸기"
 :context (spelling-error)
 :embark (office-text-range)
 :mode edit)
(:id "review.thesaurus" :ko "동의어 사전"
 :keys (:office "S-<f7>")
 :context (text selection spelling-error)
 :embark (office-text-range)
 :mode both)
(:id "review.hideInk" :ko "잉크 숨기기"
 :mode both)
(:id "review.compare" :ko "비교"
 :mode edit)
(:id "review.combine" :ko "문서 병합"
 :mode edit)
(:id "file.accessibility" :ko "접근성 검사"
 :mode both)
(:id "review.language" :ko "언어"
 :context (selection spelling-error)
 :embark (office-text-range)
 :mode edit)
(:id "review.showMarkup" :ko "변경 내용 표시"
 :mode both)
(:id "review.restrict" :ko "편집 제한"
 :mode edit)
(:id "review.readAloud" :ko "소리내어 읽기"
 :keys (:mac "M-s-SPC" :cua "C-M-SPC")
 :mode both)
(:id "readAloud.playPause" :ko "재생/일시 중지"
 :mode both)
(:id "readAloud.next" :ko "다음 문장"
 :mode both)
(:id "readAloud.previous" :ko "이전 문장"
 :mode both)
(:id "readAloud.stop" :ko "읽기 중지"
 :mode both)
(:id "readAloud.speed" :ko "읽기 속도"
 :mode both)
(:id "readAloud.skipCitations" :ko "인용 및 참고 문헌 건너뛰기"
 :mode both)
(:id "readAloud.status" :hidden "data query used by the adapter, not a user command")
;; ---- View ----
(:id "view.printLayout" :ko "인쇄 모양"
 :keys (:mac "M-s-p" :cua "C-M-p")
 :mode both)
(:id "view.webLayout" :ko "웹 모양"
 :mode both)
(:id "view.draft" :ko "초안"
 :keys (:mac "M-s-n" :cua "C-M-n")
 :mode both)
(:id "view.outline" :ko "개요"
 :keys (:mac "M-s-o" :cua "C-M-o")
 :mode both)
(:id "view.readMode" :ko "읽기 모드"
 :mode both)
(:id "view.paperColor" :ko "용지 색"
 :mode both)
(:id "view.textSmoothing" :ko "텍스트 다듬기"
 :mode both)
(:id "view.hideWhiteSpace" :ko "여백 숨기기"
 :mode both)
(:id "view.focus" :ko "포커스"
 :mode both)
(:id "view.fullScreenView" :hidden "superseded by toggle-frame-fullscreen")
(:id "view.ruler" :ko "눈금자"
 :mode both)
(:id "view.gridlines" :ko "눈금선"
 :mode both)
(:id "view.navigationPane" :ko "탐색 창(제목·쪽·검색)"
 :mode both)
(:id "view.zoom" :hidden "superseded by ui.zoom-* (Emacs page-image scaling)")
(:id "view.zoom100" :hidden "superseded by ui.zoom-reset")
(:id "view.zoomIn" :hidden "superseded by ui.zoom-in")
(:id "view.zoomOut" :hidden "superseded by ui.zoom-out")
(:id "view.onePage" :hidden "superseded by ui.zoom-fit-page")
(:id "view.multiplePages" :hidden "egui viewport layout; Emacs shows pages in windows")
(:id "view.pageWidth" :hidden "superseded by ui.zoom-fit-width")
(:id "view.darkMode" :ko "어두운 화면" :en "Dark Mode"
 :menu ("View")
 :keys (:emacs "d")
 :evil (:motion "d")
 :mode view)
(:id "view.interfaceTheme" :hidden "egui application theme; Emacs themes apply")
(:id "view.newWindow" :hidden "superseded by Emacs windows (C-x 4 c)")
(:id "view.switchWindows" :hidden "superseded by Emacs buffer switching")
(:id "view.split" :hidden "superseded by Emacs window splitting (C-x 2)")
(:id "view.arrangeAll" :hidden "superseded by Emacs window management")
(:id "view.sideBySide" :hidden "superseded by Emacs window management")
(:id "view.syncScroll" :hidden "superseded by Emacs window management")
(:id "view.fullScreen" :hidden "superseded by toggle-frame-fullscreen")
(:id "view.state" :hidden "data query used by the adapter, not a user command")
(:id "view.markdownSource" :ko "마크다운 원본 보기"
 :mode edit)
(:id "view.markdownSourceText" :hidden "data channel of view.markdownSource")
(:id "view.fieldCodes" :ko "필드 코드 보기"
 :keys (:office "M-<f9>")
 :mode both)
(:id "tools.recordMacro" :ko "매크로 기록"
 :mode both)
(:id "tools.macros" :ko "매크로"
 :keys (:office "M-<f8>")
 :mode both)
(:id "view.immersive" :ko "몰입형 리더"
 :mode both)
(:id "view.vertical" :ko "세로"
 :mode both)
(:id "view.sideToSide" :ko "좌우로 넘기기"
 :mode both)
(:id "tools.templates" :ko "서식 파일 및 추가 기능"
 :mode both)
(:id "tools.attachTemplate" :ko "서식 파일 첨부"
 :mode edit)
(:id "tools.detachTemplate" :ko "서식 파일 분리"
 :mode edit)
(:id "tools.linkStyles" :ko "문서 스타일 자동 업데이트"
 :mode edit)
(:id "tools.updateStyles" :ko "서식 파일에서 스타일 업데이트"
 :mode edit)
(:id "styles.organizer" :ko "구성 도우미"
 :mode both)
(:id "styles.copyFrom" :ko "다른 문서에서 스타일 가져오기"
 :mode edit)
(:id "styles.rename" :ko "스타일 이름 바꾸기"
 :mode edit)
;; ---- Reading ----
(:id "view.readColumnWidth" :ko "열 너비(읽기 모드)"
 :mode both)
(:id "view.readTextSize" :ko "텍스트 크기(읽기 모드)"
 :mode both)
(:id "view.readLineSpacing" :ko "줄 간격(읽기 모드)"
 :mode both)
(:id "view.readPageColor" :ko "페이지 색(읽기 모드)"
 :mode both)
;; ---- Outlining ----
(:id "outline.promoteToHeading1" :ko "제목 1로 수준 올리기"
 :context (outline-entry)
 :mode edit)
(:id "outline.promote" :ko "수준 올리기(개요)"
 :context (outline-entry)
 :mode edit)
(:id "outline.demote" :ko "수준 내리기(개요)"
 :context (outline-entry)
 :mode edit)
(:id "outline.demoteToBody" :ko "본문 텍스트로 수준 내리기"
 :context (outline-entry)
 :mode edit)
(:id "outline.level" :ko "개요 수준 설정"
 :mode edit)
(:id "outline.moveUp" :ko "위로 이동(개요)"
 :context (outline-entry)
 :mode edit)
(:id "outline.moveDown" :ko "아래로 이동(개요)"
 :context (outline-entry)
 :mode edit)
(:id "outline.expand" :ko "확장"
 :keys (:office "M-+")
 :context (outline-entry)
 :mode both)
(:id "outline.collapse" :ko "축소"
 :keys (:office "M-_")
 :context (outline-entry)
 :mode both)
(:id "outline.toggle" :ko "확장/축소"
 :mode both)
(:id "outline.selectSubtree" :ko "제목 및 내용 선택"
 :context (outline-entry)
 :mode both)
(:id "outline.showLevel" :ko "수준 표시"
 :mode both)
(:id "outline.showLevel1" :ko "1 수준 표시"
 :keys (:emacs "C-c 1")
 :context (outline-entry)
 :mode both)
(:id "outline.showLevel2" :ko "2 수준 표시"
 :keys (:emacs "C-c 2")
 :context (outline-entry)
 :mode both)
(:id "outline.showLevel3" :ko "3 수준 표시"
 :keys (:emacs "C-c 3")
 :context (outline-entry)
 :mode both)
(:id "outline.showLevel4" :ko "4 수준 표시"
 :keys (:emacs "C-c 4")
 :mode both)
(:id "outline.showLevel5" :ko "5 수준 표시"
 :keys (:emacs "C-c 5")
 :mode both)
(:id "outline.showLevel6" :ko "6 수준 표시"
 :keys (:emacs "C-c 6")
 :mode both)
(:id "outline.showLevel7" :ko "7 수준 표시"
 :keys (:emacs "C-c 7")
 :mode both)
(:id "outline.showLevel8" :ko "8 수준 표시"
 :keys (:emacs "C-c 8")
 :mode both)
(:id "outline.showLevel9" :ko "9 수준 표시"
 :keys (:emacs "C-c 9")
 :mode both)
(:id "outline.showAll" :ko "모든 수준 표시"
 :keys (:emacs "C-c 0")
 :context (outline-entry)
 :mode both)
(:id "outline.firstLineOnly" :ko "첫 줄만 표시"
 :mode both)
(:id "outline.showFormatting" :ko "텍스트 서식 표시"
 :mode both)
(:id "outline.close" :ko "개요 보기 닫기"
 :mode both)
(:id "outline.state" :hidden "data query used by the adapter, not a user command")
;; ---- Header & Footer ----
(:id "insert.closeHeader" :ko "머리글/바닥글 닫기"
 :context (header-footer)
 :embark (office-text-range)
 :mode both)
(:id "insert.removeEmptyHeaders" :ko "빈 머리글/바닥글 제거"
 :mode edit)
(:id "layout.differentFirstPage" :ko "첫 페이지를 다르게 지정"
 :context (header-footer)
 :embark (office-text-range)
 :mode edit)
(:id "layout.differentOddEven" :ko "짝수와 홀수 페이지를 다르게 지정"
 :context (header-footer)
 :embark (office-text-range)
 :mode edit)
(:id "layout.linkToPrevious" :ko "이전 머리글에 연결"
 :context (header-footer)
 :embark (office-text-range)
 :mode edit)
(:id "hf.next" :ko "다음 구역(머리글/바닥글)"
 :context (header-footer)
 :embark (office-text-range)
 :mode both)
(:id "hf.previous" :ko "이전 구역(머리글/바닥글)"
 :context (header-footer)
 :embark (office-text-range)
 :mode both)
(:id "hf.position" :ko "머리글/바닥글 위치"
 :mode edit)
;; ---- Table Design ----
(:id "table.style" :ko "표 스타일"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode edit)
(:id "table.look" :ko "표 스타일 옵션"
 :mode edit)
(:id "table.shading" :ko "음영(표)"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode edit)
(:id "table.borders" :ko "테두리(표)"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode edit)
(:id "table.newStyle" :ko "새 표 스타일"
 :mode edit)
(:id "table.modifyStyle" :ko "표 스타일 수정"
 :mode edit)
(:id "table.deleteStyle" :ko "표 스타일 삭제"
 :mode edit)
(:id "table.borderPainter" :ko "테두리 복사"
 :mode edit)
;; ---- Table Layout ----
(:id "table.viewGridlines" :ko "눈금선 보기"
 :mode both)
(:id "table.insertRowAbove" :ko "위에 행 삽입"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode edit)
(:id "table.insertRowBelow" :ko "아래에 행 삽입"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode edit)
(:id "table.insertColumnLeft" :ko "왼쪽에 열 삽입"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode edit)
(:id "table.insertColumnRight" :ko "오른쪽에 열 삽입"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode edit)
(:id "table.deleteRow" :ko "행 삭제"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode edit)
(:id "table.deleteColumn" :ko "열 삭제"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode edit)
(:id "table.deleteTable" :ko "표 삭제"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode edit)
(:id "table.deleteCells" :ko "셀 삭제"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode edit)
(:id "table.merge" :ko "셀 병합"
 :context (cell-block)
 :embark (office-table-cell)
 :mode edit)
(:id "table.split" :ko "셀 분할"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode edit)
(:id "table.splitTable" :ko "표 분할"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode edit)
(:id "table.cellAlign" :ko "셀 맞춤"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode edit)
(:id "table.textDirection" :ko "텍스트 방향(표)"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode edit)
(:id "table.autofit" :ko "자동 맞춤"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode edit)
(:id "table.distributeColumns" :ko "열 너비를 같게"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode edit)
(:id "table.distributeRows" :ko "행 높이를 같게"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode edit)
(:id "table.columnWidth" :ko "열 너비"
 :mode edit)
(:id "table.rowHeight" :ko "행 높이"
 :mode edit)
(:id "table.repeatHeader" :ko "머리글 행 반복"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode edit)
(:id "table.altText" :ko "대체 텍스트(표)"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode edit)
(:id "table.sort" :ko "정렬(표)"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode edit)
(:id "table.toText" :ko "텍스트로 변환"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode edit)
(:id "table.formula" :ko "수식(표)"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode edit)
(:id "table.selectTable" :ko "표 선택"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode both)
(:id "table.selectRow" :ko "행 선택"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode both)
(:id "table.selectColumn" :ko "열 선택"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode both)
(:id "table.selectCell" :ko "셀 선택"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode both)
(:id "table.rtl" :ko "오른쪽에서 왼쪽 표"
 :mode edit)
(:id "table.properties" :ko "표 속성…"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode edit)
(:id "table.eraser" :ko "지우개(표)"
 :mode edit)
(:id "table.resizeDrag" :hidden "mouse gesture with page coordinates; driven by the canvas mouse handlers")
(:id "table.selectAt" :hidden "mouse gesture with page coordinates; driven by the canvas mouse handlers")
(:id "table.insertAt" :hidden "mouse gesture with page coordinates; driven by the canvas mouse handlers")
(:id "table.moveDrag" :hidden "mouse gesture with page coordinates; driven by the canvas mouse handlers")
(:id "table.fitColumn" :hidden "mouse gesture with page coordinates; driven by the canvas mouse handlers")
(:id "table.cellMargins" :ko "셀 여백"
 :context (table table-cell cell-block)
 :embark (office-table office-table-cell)
 :mode edit)
;; ---- Picture Format ----
(:id "picture.size" :ko "그림 크기"
 :context (picture)
 :embark (office-picture)
 :mode edit)
(:id "picture.crop" :ko "자르기"
 :context (picture)
 :embark (office-picture)
 :mode edit)
(:id "picture.altText" :ko "대체 텍스트"
 :context (picture)
 :embark (office-picture)
 :mode edit)
(:id "picture.corrections" :ko "수정"
 :mode edit)
(:id "picture.color" :ko "색"
 :mode edit)
(:id "picture.iconColor" :ko "그래픽 채우기"
 :mode edit)
(:id "picture.effects" :ko "꾸밈 효과"
 :mode edit)
(:id "picture.transparency" :ko "투명도"
 :mode edit)
(:id "picture.removeBackground" :ko "배경 제거"
 :mode edit)
(:id "picture.compress" :ko "그림 압축"
 :mode edit)
(:id "picture.reset" :ko "그림 원래대로"
 :context (picture)
 :embark (office-picture)
 :mode edit)
(:id "picture.change" :ko "그림 바꾸기"
 :context (picture)
 :embark (office-picture)
 :mode edit)
(:id "picture.style" :ko "그림 스타일"
 :context (picture)
 :embark (office-picture)
 :mode edit)
(:id "picture.border" :ko "그림 테두리"
 :context (picture)
 :embark (office-picture)
 :mode edit)
;; ---- Shape Format ----
(:id "view.formatShapePane" :ko "도형 서식 창"
 :context (picture shape text-box chart smartart)
 :embark (office-picture office-shape)
 :mode both)
(:id "object.altText" :ko "대체 텍스트 편집"
 :context (shape text-box chart smartart)
 :embark (office-shape)
 :mode edit)
(:id "shape.outline" :ko "도형 윤곽선"
 :context (shape text-box)
 :embark (office-shape)
 :mode edit)
(:id "shape.size" :ko "도형 크기"
 :mode edit)
(:id "shape.rotation" :ko "도형 회전"
 :mode edit)
(:id "shape.effects" :ko "도형 효과"
 :mode edit)
(:id "shape.change" :ko "도형 모양 변경"
 :context (shape)
 :embark (office-shape)
 :mode edit)
(:id "shape.textDirection" :ko "텍스트 방향(도형)"
 :context (text-box)
 :embark (office-shape)
 :mode edit)
(:id "shape.alignText" :ko "텍스트 맞춤"
 :context (text-box)
 :embark (office-shape)
 :mode edit)
(:id "shape.link" :ko "링크 만들기"
 :context (text-box)
 :embark (office-shape)
 :mode edit)
(:id "shape.breakLink" :ko "링크 끊기"
 :context (text-box)
 :embark (office-shape)
 :mode edit)
(:id "shape.fill" :ko "도형 채우기"
 :context (shape text-box)
 :embark (office-shape)
 :mode edit)
(:id "canvas.fit" :ko "맞춤(캔버스)"
 :mode edit)
(:id "canvas.expand" :ko "확장(캔버스)"
 :mode edit)
(:id "canvas.scale" :ko "그리기 크기 조정"
 :mode edit)
(:id "select.member" :hidden "mouse: click on a drawing-canvas member")
(:id "canvas.member" :ko "캔버스 구성 요소"
 :mode edit)
(:id "wordArt.style" :ko "WordArt 스타일"
 :context (text-box)
 :embark (office-shape)
 :mode edit)
(:id "wordArt.textFill" :ko "텍스트 채우기"
 :mode edit)
(:id "wordArt.textOutline" :ko "텍스트 윤곽선"
 :mode edit)
(:id "wordArt.transform" :ko "변환"
 :mode edit)
(:id "shape.connect" :ko "도형 연결"
 :mode edit)
;; ---- SmartArt Design ----
(:id "smartArt.items" :ko "항목 편집"
 :mode edit)
(:id "smartArt.textPane" :ko "텍스트 창"
 :context (smartart)
 :embark (office-shape)
 :mode both)
(:id "smartArt.addShape" :ko "도형 추가"
 :context (smartart)
 :embark (office-shape)
 :mode edit)
(:id "smartArt.promote" :ko "수준 올리기(SmartArt)"
 :context (smartart)
 :embark (office-shape)
 :mode edit)
(:id "smartArt.demote" :ko "수준 내리기(SmartArt)"
 :context (smartart)
 :embark (office-shape)
 :mode edit)
(:id "smartArt.layout" :ko "레이아웃 변경"
 :context (smartart)
 :embark (office-shape)
 :mode edit)
(:id "smartArt.colors" :ko "색 변경"
 :context (smartart)
 :embark (office-shape)
 :mode edit)
(:id "smartArt.itemColor" :ko "항목 색"
 :mode edit)
(:id "smartArt.reset" :ko "그래픽 원래대로"
 :context (smartart)
 :embark (office-shape)
 :mode edit)
;; ---- Chart Design ----
(:id "chart.type" :ko "차트 종류 변경"
 :context (chart)
 :embark (office-shape)
 :mode edit)
(:id "chart.editData" :ko "데이터 편집"
 :context (chart)
 :embark (office-shape)
 :mode edit)
(:id "chart.title" :ko "차트 제목"
 :context (chart)
 :embark (office-shape)
 :mode edit)
(:id "chart.legend" :ko "범례"
 :context (chart)
 :embark (office-shape)
 :mode edit)
(:id "chart.dataLabels" :ko "데이터 레이블"
 :context (chart)
 :embark (office-shape)
 :mode edit)
;; ---- Equation ----
(:id "equation.edit" :ko "수식 편집"
 :context (equation)
 :mode both)
(:id "equation.exit" :ko "수식 편집 끝내기"
 :mode both)
(:id "equation.type" :hidden "routed from typing while the caret is in an equation")
(:id "equation.insertStructure" :ko "구조 삽입"
 :mode edit)
(:id "equation.insertSymbol" :ko "수식 기호 삽입"
 :mode edit)
(:id "equation.move" :hidden "routed from caret keys while the caret is in an equation")
(:id "equation.backspace" :hidden "routed from DEL while the caret is in an equation")
(:id "equation.delete" :hidden "routed from <delete> while the caret is in an equation")
(:id "equation.deleteSurrounding" :hidden "routed from editing keys while the caret is in an equation")
(:id "equation.enter" :hidden "routed from RET while the caret is in an equation")
(:id "equation.convert" :ko "수식 변환"
 :context (equation)
 :mode edit)
(:id "equation.inputFormat" :ko "입력 형식"
 :context (equation)
 :mode both)
(:id "equation.normalText" :ko "일반 텍스트"
 :mode both)
(:id "equation.display" :ko "표시 형식 변경(디스플레이/인라인)"
 :context (equation)
 :mode edit)
(:id "equation.justify" :ko "수식 맞춤"
 :context (equation)
 :mode edit)
(:id "equation.number" :ko "수식 번호"
 :context (equation)
 :mode edit)
(:id "equation.set" :hidden "applied by the equation editor")
(:id "equation.get" :hidden "data query used by the adapter, not a user command")
(:id "equation.gallery" :ko "수식 갤러리"
 :mode both)
(:id "equation.structureActions" :hidden "data query used by the adapter, not a user command")
(:id "equation.structure" :ko "구조 변경"
 :mode edit)
;; ---- Developer ----
(:id "developer.richText" :ko "서식 있는 텍스트 콘텐츠 컨트롤"
 :mode edit)
(:id "developer.plainText" :ko "일반 텍스트 콘텐츠 컨트롤"
 :mode edit)
(:id "developer.picture" :ko "그림 콘텐츠 컨트롤"
 :mode edit)
(:id "developer.buildingBlock" :ko "문서 블록 갤러리 콘텐츠 컨트롤"
 :mode edit)
(:id "developer.checkBox" :ko "확인란 콘텐츠 컨트롤"
 :mode edit)
(:id "developer.comboBox" :ko "콤보 상자 콘텐츠 컨트롤"
 :mode edit)
(:id "developer.dropDown" :ko "드롭다운 목록 콘텐츠 컨트롤"
 :mode edit)
(:id "developer.datePicker" :ko "날짜 선택 콘텐츠 컨트롤"
 :mode edit)
(:id "developer.repeatingSection" :ko "반복 구역 콘텐츠 컨트롤"
 :mode edit)
(:id "developer.designMode" :ko "디자인 모드"
 :mode both)
(:id "developer.properties" :ko "속성(콘텐츠 컨트롤)"
 :mode edit)
(:id "developer.control" :hidden "data query used by the adapter, not a user command")
(:id "developer.toggleCheckBox" :ko "확인란 선택/해제"
 :mode edit)
(:id "developer.chooseItem" :ko "목록 항목 선택"
 :mode edit)
(:id "developer.setDate" :ko "날짜 설정"
 :mode edit)
(:id "developer.removeControl" :ko "콘텐츠 컨트롤 제거"
 :mode edit)
;; ---- Title Bar ----
(:id "tools.search" :hidden "superseded by ui.command-palette")
;; ---- Status Bar ----
(:id "font.missing" :hidden "status-bar query; shown in the mode line")
;; ---- Agents ----
(:id "file.closeDocument" :hidden "agent API")
(:id "document.inspect" :hidden "agent API")
(:id "document.text" :hidden "agent API")
(:id "document.paragraph" :hidden "agent API")
(:id "document.selection" :hidden "agent API")
(:id "document.layout" :hidden "agent API")
(:id "document.setText" :hidden "agent API")
;; ---- Emacs-side (ui.*) ----
(:id "ui.scroll-down" :ko "아래로 스크롤"
 :en "Scroll Down"
 :menu ("View" "Navigate")
 :keys (:emacs "SPC" :view "j")
 :evil (:motion "j")
 :mode view)
(:id "ui.scroll-up" :ko "위로 스크롤"
 :en "Scroll Up"
 :menu ("View" "Navigate")
 :keys (:emacs "S-SPC" :view ("k" "DEL"))
 :evil (:motion "k")
 :mode view)
(:id "ui.page-next" :ko "다음 페이지"
 :en "Next Page"
 :menu ("View" "Navigate")
 :keys (:emacs "n")
 :evil (:motion "J")
 :mode view)
(:id "ui.page-prev" :ko "이전 페이지"
 :en "Previous Page"
 :menu ("View" "Navigate")
 :keys (:emacs "p")
 :evil (:motion "K")
 :mode view)
(:id "ui.page-first" :ko "첫 페이지"
 :en "First Page"
 :menu ("View" "Navigate")
 :keys (:emacs "<")
 :evil (:motion "g g")
 :mode view)
(:id "ui.page-last" :ko "마지막 페이지"
 :en "Last Page"
 :menu ("View" "Navigate")
 :keys (:emacs ">")
 :evil (:motion "G")
 :mode view)
(:id "ui.page-goto" :ko "페이지로 이동"
 :en "Go to Page"
 :menu ("View" "Navigate")
 :keys (:emacs "M-g M-g" :view "G")
 :evil (:motion "g p")
 :context (page-thumbnail)
 :embark (office-page)
 :mode both)
(:id "ui.properties-pane" :ko "속성 창"
 :en "Properties Pane"
 :menu ("View" "Show")
 :keys (:emacs "C-c C-e")
 :mode both)
(:id "ui.crop-picture" :ko "그림 자르기 모드"
 :en "Crop Picture Mode"
 :menu ("Picture Format" "Size")
 :context (picture)
 :mode edit)
(:id "ui.zoom-in" :ko "확대"
 :en "Zoom In"
 :menu ("View" "Zoom")
 :keys (:emacs "C-x C-=")
 :evil (:motion "+")
 :mode both)
(:id "ui.zoom-out" :ko "축소"
 :en "Zoom Out"
 :menu ("View" "Zoom")
 :keys (:emacs "C-x C--")
 :evil (:motion "-")
 :mode both)
(:id "ui.zoom-reset" :ko "100%"
 :en "Zoom 100%"
 :menu ("View" "Zoom")
 :keys (:emacs "C-x C-0" :view "0")
 :evil (:motion "=")
 :mode both)
(:id "ui.zoom-fit-width" :ko "페이지 너비"
 :en "Fit Page Width"
 :menu ("View" "Zoom")
 :keys (:emacs "C-c C-w")
 :evil (:motion "z w")
 :mode both)
(:id "ui.zoom-fit-page" :ko "한 페이지"
 :en "Fit One Page"
 :menu ("View" "Zoom")
 :keys (:emacs "C-c C-p")
 :evil (:motion "z p")
 :mode both)
(:id "ui.toggle-text-view" :ko "이미지/텍스트 보기 전환"
 :en "Toggle Image/Text View"
 :menu ("View" "Views")
 :keys (:emacs "C-c C-t" :view "t")
 :evil (:motion "z v")
 :mode both)
(:id "ui.toggle-read-only" :ko "읽기 전용/편집 전환"
 :en "Toggle Read-Only/Edit"
 :menu ("Review" "Protect")
 :keys (:emacs "C-x C-q")
 :mode both)
(:id "ui.outline" :ko "탐색 창"
 :en "Navigation Pane"
 :menu ("View" "Show")
 :keys (:emacs "C-c C-o" :view "o")
 :evil (:motion "o")
 :mode both)
(:id "ui.bookmark-set" :ko "책갈피 설정(Emacs)"
 :en "Set Emacs Bookmark"
 :menu ("View" "Bookmarks")
 :keys (:emacs "C-x r m")
 :evil (:motion "m")
 :context (bookmark page-thumbnail)
 :embark (office-page)
 :mode both)
(:id "ui.bookmark-jump" :ko "책갈피로 이동(Emacs)"
 :en "Jump to Emacs Bookmark"
 :menu ("View" "Bookmarks")
 :keys (:emacs "C-x r b")
 :evil (:motion "'")
 :mode both)
(:id "ui.command-palette" :ko "명령 검색"
 :en "Command Palette"
 :menu ("Title Bar")
 :keys (:emacs "C-c C-SPC")
 :mode both)
(:id "ui.ribbon" :ko "리본 메뉴"
 :en "Ribbon Menu"
 :menu ("View")
 :keys (:emacs "C-c .")
 :evil (:motion "?")
 :mode both)
(:id "ui.context-menu" :ko "바로 가기 메뉴"
 :en "Context Menu"
 :menu ("View")
 :keys (:emacs "<menu>" :office "S-<f10>")
 :mode both)
(:id "ui.undo-history" :ko "실행 취소 목록"
 :en "Undo History"
 :menu ("Quick Access Toolbar")
 :keys (:emacs "C-c C-/")
 :evil (:normal "g u")
 :strip t
 :mode edit)
(:id "ui.kill-line" :ko "줄 끝까지 잘라내기"
 :en "Cut to Line End"
 :menu ("Home" "Clipboard")
 :keys (:emacs "C-k")
 :evil (:normal "D")
 :mode edit)
(:id "ui.follow-link" :ko "하이퍼링크 열기"
 :en "Open Hyperlink"
 :menu ("Insert" "Links")
 :keys (:emacs "C-c C-l")
 :evil (:motion "g x")
 :context (hyperlink)
 :embark (office-hyperlink)
 :mode both)
(:id "ui.copy-link" :ko "하이퍼링크 복사"
 :en "Copy Hyperlink"
 :menu ("Insert" "Links")
 :context (hyperlink)
 :embark (office-hyperlink)
 :mode both)
(:id "ui.go-to-note" :ko "각주/미주로 이동"
 :en "Go to Footnote/Endnote"
 :menu ("References" "Footnotes")
 :context (footnote endnote)
 :embark (office-text-range)
 :mode both)
(:id "ui.edit-header-footer" :ko "머리글/바닥글 편집 열기"
 :en "Edit Header/Footer Here"
 :menu ("Insert" "Header & Footer")
 :context (header-footer)
 :embark (office-text-range)
 :mode edit)
;; View keys shared with the other paged formats (HWP, PDF).
(:id "ui.ribbon-view-key" :ko "리본 메뉴" :en "Ribbon Menu" :mode view :keys (:emacs "?"))
(:id "ui.scroll-left" :ko "왼쪽으로 스크롤" :en "Scroll Left" :mode view :keys (:emacs "h"))
(:id "ui.scroll-right" :ko "오른쪽으로 스크롤" :en "Scroll Right" :mode view :keys (:emacs "l"))
(:id "ui.page-thumbnails" :ko "쪽 모양 보기" :en "Page Thumbnails" :mode view :menu ("View") :keys (:emacs "T") :context (page-thumbnail))
(:id "ui.zoom-in-quick" :ko "확대" :en "Zoom In" :mode view :keys (:emacs "=" :office "+"))
(:id "ui.zoom-out-quick" :ko "축소" :en "Zoom Out" :mode view :keys (:emacs "-"))
(:id "ui.fit-width" :ko "폭 맞춤" :en "Fit Width" :mode view :keys (:emacs "W"))
(:id "ui.fit-height" :ko "쪽 높이 맞춤" :en "Fit Height" :mode view :keys (:emacs "H"))
(:id "ui.rotate-cw" :ko "오른쪽으로 회전" :en "Rotate Clockwise" :mode view :menu ("View") :keys (:emacs "r"))
(:id "ui.rotate-ccw" :ko "왼쪽으로 회전" :en "Rotate Counter-Clockwise" :mode view :menu ("View") :keys (:emacs "R"))
(:id "ui.text-view-scope" :ko "텍스트 보기 범위 전환" :en "Toggle Text View Scope" :mode view :menu ("View") :keys (:emacs "m"))
(:id "ui.presentation" :ko "프레젠테이션 보기" :en "Presentation Mode" :mode view :menu ("View") :keys (:emacs "P"))
(:id "ui.copy-page-text" :ko "쪽 텍스트 복사" :en "Copy Page Text" :mode view :keys (:emacs "w") :embark (office-page))
(:id "ui.occur" :ko "전체 찾기" :en "Find All (Occur)" :mode view :menu ("Edit") :keys (:emacs "s"))
(:id "ui.document-info" :ko "문서 정보" :en "Document Info" :mode view :menu ("File") :keys (:emacs "i"))
(:id "ui.revert" :ko "다시 불러오기" :en "Reload from Disk" :mode view :menu ("File") :keys (:emacs "g"))
(:id "ui.quit" :ko "창 닫기" :en "Quit Window" :mode view :keys (:emacs "q"))
(:id "ui.search-next" :ko "다음 찾기" :en "Next Match" :mode view :keys (:emacs "M-n"))
(:id "ui.search-previous" :ko "이전 찾기" :en "Previous Match" :mode view :keys (:emacs "M-p"))
)
