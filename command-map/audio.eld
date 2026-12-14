((:id "file.save_as"
  :ko "다른 이름으로 저장"
  :en "Save As..."
  :menu ("File")
  :keys (:emacs "C-x C-w" :mac "s-S")
  :strip t
  :mode both)

 (:id "file.bounce"
  :ko "바운스 / 내보내기"
  :en "Bounce / Export..."
  :menu ("File")
  :keys (:emacs "C-c C-e")
  :strip t
  :mode both)

 (:id "edit.undo"
  :ko "실행 취소"
  :en "Undo"
  :menu ("Edit")
  :keys (:emacs "C-/" :mac "s-z" :cua "C-z")
  :evil (:normal "u")
  :strip t
  :mode edit)

 (:id "edit.redo"
  :ko "다시 실행"
  :en "Redo"
  :menu ("Edit")
  :keys (:emacs "C-?" :mac "s-Z" :cua "C-y")
  :evil (:normal "C-r")
  :mode edit)

 (:id "edit.cut"
  :ko "잘라내기"
  :en "Cut"
  :menu ("Edit")
  :keys (:mac "s-x" :cua "C-x")
  :evil (:normal "d" :visual "d")
  :context (selection clip)
  :mode edit)

 (:id "edit.copy"
  :ko "복사"
  :en "Copy"
  :menu ("Edit")
  :keys (:mac "s-c" :cua "C-c")
  :evil (:normal "y" :visual "y")
  :context (selection clip)
  :mode both)

 (:id "edit.paste"
  :ko "붙여넣기"
  :en "Paste"
  :menu ("Edit")
  :keys (:mac "s-v" :cua "C-v")
  :evil (:normal "p")
  :context (timeline track)
  :mode edit)

 (:id "edit.separate"
  :ko "클립 분할"
  :en "Separate / Split Clip"
  :menu ("Edit")
  :keys (:emacs "C-c C-s" :mac "s-e")
  :evil (:normal "g s")
  :context (timeline clip)
  :strip t
  :mode edit)

 (:id "edit.trim_to_selection"
  :ko "선택 구간으로 자르기"
  :en "Trim to Selection"
  :menu ("Edit")
  :keys (:emacs "C-c C-r" :mac "s-t")
  :context (selection)
  :mode edit)

 (:id "edit.strip_silence"
  :ko "무음 구간 제거"
  :en "Strip Silence"
  :menu ("Edit")
  :context (track clip)
  :mode edit)

 (:id "track.new"
  :ko "새 트랙 추가"
  :en "New Track"
  :menu ("Track")
  :keys (:mac "s-N")
  :context (timeline)
  :mode edit)

 (:id "transport.play"
  :ko "재생 / 정지"
  :en "Play / Stop"
  :menu ("Transport")
  :keys (:view "SPC" :emacs "C-c SPC")
  :evil (:motion "SPC" :normal "SPC")
  :strip t
  :mode both)

 (:id "transport.loop"
  :ko "구간 반복 토글"
  :en "Toggle Loop Playback"
  :menu ("Transport")
  :keys (:view "l" :emacs "C-c C-p")
  :evil (:motion "g l")
  :strip t
  :mode both)

 (:id "analysis.spectrogram"
  :ko "스펙트로그램 분석"
  :en "Compute Spectrogram"
  :menu ("Analysis")
  :keys (:emacs "C-c C-a")
  :context (timeline)
  :strip t
  :mode both)

 (:id "analysis.pitch"
  :ko "피치 곡선(F0) 분석"
  :en "Compute Pitch Contour (F0)"
  :menu ("Analysis")
  :context (timeline)
  :mode both)

 (:id "analysis.power"
  :ko "파워 / LUFS 곡선"
  :en "Compute Power / LUFS Curve"
  :menu ("Analysis")
  :context (timeline)
  :mode both)

 (:id "analysis.formant"
  :ko "포먼트 트랙 분석"
  :en "Compute Formant Tracks"
  :menu ("Analysis")
  :context (timeline)
  :mode both)

 (:id "tiers.add"
  :ko "라벨 / 구간 추가"
  :en "Add Label / Region"
  :menu ("Labels")
  :keys (:view "m" :emacs "C-c C-m")
  :context (timeline selection label-tier)
  :strip t
  :mode edit)

 (:id "tiers.export_org"
  :ko "라벨 Org 테이블로 내보내기"
  :en "Export Labels to Org Table"
  :menu ("Labels")
  :keys (:emacs "C-c C-o")
  :context (label-tier)
  :mode both)

 (:id "plugins.scan"
  :ko "CLAP/VST3/AU 플러그인 스캔"
  :en "Scan CLAP/VST3/AU Plugins"
  :menu ("Plugins")
  :context (mixer-strip plugin-slot)
  :mode both)

 (:id "pcm.zero_crossing"
  :ko "영교차점 스냅"
  :en "Snap to Zero Crossing"
  :menu ("Edit")
  :keys (:view "z" :emacs "C-c C-z")
  :context (timeline selection)
  :mode both)

 (:id "ui.zoom-in"
  :ko "확대"
  :en "Zoom In"
  :menu ("View")
  :keys (:view "+" :mac "s-+")
  :evil (:motion "+")
  :mode both)

 (:id "ui.zoom-out"
  :ko "축소"
  :en "Zoom Out"
  :menu ("View")
  :keys (:view "-" :mac "s--")
  :evil (:motion "-")
  :mode both)

 (:id "ui.zoom-fit"
  :ko "전체 맞춤"
  :en "Zoom Fit"
  :menu ("View")
  :keys (:view "=" :mac "s-0")
  :evil (:motion "=")
  :mode both))
