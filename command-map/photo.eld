;; Command map for image mode (engine storytold/photocraft).  -*- lisp-data -*-
;; Engine catalog: engines/photo.json (storytold/photocraft @ f58d30c04719).
;; Schema and key conventions: CONVENTIONS.md.  Grouped by menu.
;; Every engine command not offered in the Emacs window is hidden with a reason;
;; M-x office-reader-photo-run-command (ui.run-command) still runs any of them.
(

 ;; ---- File (파일)
 (:id "file.new"
   :ko "새로 만들기"
   :menu ("File")
   :keys (:mac "s-n" :cua "C-n")
   :mode both)
 (:id "ui.open"
   :ko "열기"
   :en "Open…"
   :menu ("File")
   :keys (:emacs "C-x C-f" :mac "s-o" :cua "C-o")
   :mode both)
 (:id "ui.save"
   :ko "저장"
   :en "Save"
   :menu ("File")
   :keys (:emacs "C-x C-s" :mac "s-s" :cua "C-s")
   :mode both)
 (:id "ui.save-as"
   :ko "다른 이름으로 저장"
   :en "Save As…"
   :menu ("File")
   :keys (:emacs "C-x C-w" :mac "s-S" :cua "<f12>")
   :mode both)
 (:id "ui.export"
   :ko "내보내기"
   :en "Export a copy…"
   :menu ("File" "Export")
   :keys (:emacs "C-c C-x")
   :mode both)
 (:id "ui.print"
   :ko "인쇄"
   :en "Print…"
   :menu ("File")
   :keys (:mac "s-p" :cua "C-p")
   :mode both)
 (:id "ui.print-preview"
   :ko "인쇄 미리 보기"
   :en "Print Preview"
   :menu ("File")
   :mode both)
 (:id "ui.document-info"
   :ko "문서 정보"
   :en "Document Info"
   :menu ("File")
   :keys (:emacs "i")
   :evil (:motion "g i")
   :mode view)
 (:id "file.fileInfo"
   :ko "파일 정보"
   :menu ("File")
   :keys (:mac "M-s-I" :cua "C-M-S-i")
   :mode both)
 (:id "file.revert"
   :ko "되돌리기"
   :menu ("File")
   :keys (:emacs "C-x x g")
   :mode both)
 (:id "file.close"
   :ko "닫기"
   :menu ("File")
   :keys (:mac "s-w" :cua "C-w")
   :mode both)
 (:id "file.saveACopy"
   :ko "사본 저장"
   :menu ("File")
   :keys (:mac "M-s-s" :cua "C-M-s")
   :mode both)
 (:id "file.openAs"
   :ko "다른 형식으로 열기"
   :menu ("File")
   :keys (:mac "M-s-O" :cua "C-M-S-o")
   :mode both)
 (:id "file.placeEmbedded"
   :ko "포함 가져오기"
   :menu ("File")
   :mode edit)
 (:id "file.placeLinked"
   :ko "연결 가져오기"
   :menu ("File")
   :mode edit)
 (:id "file.automate.fitImage"
   :ko "이미지 맞추기"
   :menu ("File" "Automate")
   :mode edit)
 (:id "file.export.layersToFiles"
   :ko "레이어를 파일로 내보내기"
   :menu ("File" "Export")
   :mode both)
 (:id "file.export.layerCompsToFiles"
   :ko "레이어 구성을 파일로 내보내기"
   :menu ("File" "Export")
   :mode both)
 (:id "file.export.quickExport"
   :ko "빠른 내보내기"
   :menu ("File" "Export")
   :mode both)
 (:id "file.scripts.flattenAllLayerEffects"
   :ko "모든 레이어 효과 병합"
   :menu ("File" "Scripts")
   :mode edit)
 (:id "file.scripts.flattenAllMasks"
   :ko "모든 마스크 병합"
   :menu ("File" "Scripts")
   :mode edit)
 (:id "file.scripts.deleteAllEmptyLayers"
   :ko "빈 레이어 모두 삭제"
   :menu ("File" "Scripts")
   :mode edit)

 ;; ---- Edit (편집)
 (:id "edit.undo"
   :ko "실행 취소"
   :menu ("Edit")
   :keys (:emacs "C-/" :mac "s-z" :office "C-_" :cua "C-z")
   :evil (:normal "u")
   :strip t
   :mode edit)
 (:id "edit.redo"
   :ko "다시 실행"
   :menu ("Edit")
   :keys (:emacs "C-?" :mac "s-Z" :cua "C-y")
   :evil (:normal "C-r")
   :strip t
   :mode edit)
 (:id "ui.undo-history"
   :ko "실행 취소 목록"
   :en "Undo history"
   :menu ("Edit")
   :keys (:emacs "C-c C-u")
   :mode edit)
 (:id "ui.toggle-read-only"
   :ko "읽기 전용/편집 전환"
   :en "Toggle read-only/edit"
   :menu ("Edit")
   :keys (:emacs "C-x C-q")
   :strip t
   :mode both)
 (:id "edit.toggleLastState"
   :ko "마지막 상태 전환"
   :menu ("Edit")
   :keys (:mac "M-s-z" :cua "C-M-z")
   :mode edit)
 (:id "edit.fade"
   :ko "페이드"
   :menu ("Edit")
   :keys (:mac "s-F" :cua "C-S-f")
   :mode edit)
 (:id "edit.fill"
   :ko "칠…"
   :menu ("Edit")
   :keys (:emacs "C-c C-f")
   :mode edit)
 (:id "edit.fillForeground"
   :ko "전경색으로 칠"
   :menu ("Edit")
   :keys (:mac "M-DEL")
   :mode edit)
 (:id "edit.fillBackground"
   :ko "배경색으로 칠"
   :menu ("Edit")
   :keys (:mac "s-DEL")
   :mode edit)
 (:id "edit.stroke"
   :ko "선 만들기"
   :menu ("Edit")
   :mode edit)
 (:id "edit.clear"
   :ko "지우기"
   :menu ("Edit")
   :keys (:office "<delete>")
   :context (selection)
   :mode edit)
 (:id "edit.deleteAndFillSelection"
   :ko "삭제 후 칠 (콘텐츠 인식)"
   :menu ("Edit")
   :context (selection)
   :mode edit)
 (:id "edit.contentAwareFill"
   :ko "콘텐츠 인식 칠"
   :menu ("Edit")
   :context (selection)
   :mode edit)
 (:id "edit.contentAwareScale"
   :ko "콘텐츠 인식 비율"
   :menu ("Edit")
   :keys (:mac "M-s-C" :cua "C-M-S-c")
   :mode edit)
 (:id "edit.transform.rotate180"
   :ko "180도 회전 (변형)"
   :menu ("Edit" "Transform")
   :mode edit)
 (:id "edit.transform.rotate90Cw"
   :ko "90도 시계 방향 회전 (변형)"
   :menu ("Edit" "Transform")
   :mode edit)
 (:id "edit.transform.rotate90Ccw"
   :ko "90도 반시계 방향 회전 (변형)"
   :menu ("Edit" "Transform")
   :mode edit)
 (:id "edit.transform.flipHorizontal"
   :ko "가로로 뒤집기 (변형)"
   :menu ("Edit" "Transform")
   :mode edit)
 (:id "edit.transform.flipVertical"
   :ko "세로로 뒤집기 (변형)"
   :menu ("Edit" "Transform")
   :mode edit)
 (:id "edit.transform"
   :ko "자유 변형"
   :menu ("Edit")
   :keys (:mac "s-t" :cua "C-t")
   :mode edit)
 (:id "edit.copy"
   :ko "복사"
   :menu ("Edit")
   :keys (:emacs "M-w" :mac "s-c" :cua "C-c")
   :context (selection)
   :mode both)
 (:id "edit.cut"
   :ko "잘라내기"
   :menu ("Edit")
   :keys (:emacs "C-w" :mac "s-x" :cua "C-x")
   :context (selection)
   :mode edit)
 (:id "edit.paste"
   :ko "붙여넣기"
   :menu ("Edit")
   :keys (:emacs "C-y" :mac "s-v" :cua "C-v")
   :context (canvas)
   :mode edit)

 ;; ---- Image (이미지)
 (:id "image.imageSize"
   :ko "이미지 크기"
   :menu ("Image")
   :keys (:mac "M-s-i" :cua "C-M-i")
   :mode edit)
 (:id "image.canvasSize"
   :ko "캔버스 크기"
   :menu ("Image")
   :keys (:mac "M-s-c" :cua "C-M-c")
   :mode edit)
 (:id "image.crop"
   :ko "자르기"
   :menu ("Image")
   :keys (:emacs "C-c C-k")
   :context (selection)
   :strip t
   :mode edit)
 (:id "image.trim"
   :ko "트림"
   :menu ("Image")
   :mode edit)
 (:id "image.imageRotation.90cw"
   :ko "90도 시계 방향 회전"
   :menu ("Image" "Image Rotation")
   :keys (:emacs "C-c >")
   :mode edit)
 (:id "image.imageRotation.90ccw"
   :ko "90도 반시계 방향 회전"
   :menu ("Image" "Image Rotation")
   :keys (:emacs "C-c <")
   :mode edit)
 (:id "image.imageRotation.180"
   :ko "180도 회전"
   :menu ("Image" "Image Rotation")
   :mode edit)
 (:id "image.imageRotation.flipCanvasHorizontal"
   :ko "캔버스 가로로 뒤집기"
   :menu ("Image" "Image Rotation")
   :mode edit)
 (:id "image.imageRotation.flipCanvasVertical"
   :ko "캔버스 세로로 뒤집기"
   :menu ("Image" "Image Rotation")
   :mode edit)
 (:id "image.rotation.arbitrary"
   :ko "임의 회전"
   :menu ("Image" "Image Rotation")
   :mode edit)
 (:id "image.mode.rgb"
   :ko "RGB 색상"
   :menu ("Image" "Mode")
   :mode edit)
 (:id "image.mode.grayscale"
   :ko "회색조"
   :menu ("Image" "Mode")
   :mode edit)
 (:id "image.mode.cmyk"
   :ko "CMYK 색상"
   :menu ("Image" "Mode")
   :mode edit)
 (:id "image.mode.lab"
   :ko "Lab 색상"
   :menu ("Image" "Mode")
   :mode edit)
 (:id "image.mode.bits8"
   :ko "8bit/채널"
   :menu ("Image" "Mode")
   :mode edit)
 (:id "image.mode.bits16"
   :ko "16bit/채널"
   :menu ("Image" "Mode")
   :mode edit)
 (:id "image.mode.bits32"
   :ko "32bit/채널"
   :menu ("Image" "Mode")
   :mode edit)
 (:id "image.autoTone"
   :ko "자동 톤"
   :menu ("Image")
   :keys (:mac "s-L" :cua "C-S-l")
   :strip t
   :mode edit)
 (:id "image.autoContrast"
   :ko "자동 대비"
   :menu ("Image")
   :keys (:mac "M-s-L" :cua "C-M-S-l")
   :mode edit)
 (:id "image.autoColor"
   :ko "자동 색상"
   :menu ("Image")
   :keys (:mac "s-B" :cua "C-S-b")
   :mode edit)
 (:id "image.adjustments.brightnessContrast"
   :ko "명도/대비"
   :menu ("Image" "Adjustments")
   :strip t
   :mode edit)
 (:id "image.adjustments.levels"
   :ko "레벨"
   :menu ("Image" "Adjustments")
   :keys (:mac "s-l" :cua "C-l")
   :strip t
   :mode edit)
 (:id "image.adjustments.curves"
   :ko "곡선"
   :menu ("Image" "Adjustments")
   :keys (:mac "s-m" :cua "C-m")
   :strip t
   :mode edit)
 (:id "image.adjustments.exposure"
   :ko "노출"
   :menu ("Image" "Adjustments")
   :mode edit)
 (:id "image.adjustments.vibrance"
   :ko "활기"
   :menu ("Image" "Adjustments")
   :mode edit)
 (:id "image.adjustments.hueSaturation"
   :ko "색조/채도"
   :menu ("Image" "Adjustments")
   :keys (:mac "s-u" :cua "C-u")
   :strip t
   :mode edit)
 (:id "image.adjustments.colorBalance"
   :ko "색상 균형"
   :menu ("Image" "Adjustments")
   :keys (:mac "s-b" :cua "C-b")
   :mode edit)
 (:id "image.adjustments.blackWhite"
   :ko "흑백"
   :menu ("Image" "Adjustments")
   :keys (:mac "M-s-B" :cua "C-M-S-b")
   :mode edit)
 (:id "image.adjustments.photoFilter"
   :ko "포토 필터"
   :menu ("Image" "Adjustments")
   :mode edit)
 (:id "image.adjustments.channelMixer"
   :ko "채널 혼합"
   :menu ("Image" "Adjustments")
   :mode edit)
 (:id "image.adjustments.invert"
   :ko "반전"
   :menu ("Image" "Adjustments")
   :keys (:mac "s-i" :cua "C-i")
   :mode edit)
 (:id "image.adjustments.posterize"
   :ko "포스터화"
   :menu ("Image" "Adjustments")
   :mode edit)
 (:id "image.adjustments.threshold"
   :ko "한계값"
   :menu ("Image" "Adjustments")
   :mode edit)
 (:id "image.adjustments.gradientMap"
   :ko "그레이디언트 맵"
   :menu ("Image" "Adjustments")
   :mode edit)
 (:id "image.adjustments.selectiveColor"
   :ko "선택 가능한 색상"
   :menu ("Image" "Adjustments")
   :mode edit)
 (:id "image.adjustments.desaturate"
   :ko "채도 감소"
   :menu ("Image" "Adjustments")
   :keys (:mac "s-U" :cua "C-S-u")
   :mode edit)
 (:id "image.adjustments.equalize"
   :ko "균등화"
   :menu ("Image" "Adjustments")
   :mode edit)
 (:id "image.adjustments.shadowsHighlights"
   :ko "그림자/하이라이트"
   :menu ("Image" "Adjustments")
   :mode edit)
 (:id "image.adjustments.replaceColor"
   :ko "색상 대체"
   :menu ("Image" "Adjustments")
   :mode edit)
 (:id "image.adjustments.matchColor"
   :ko "색상 일치"
   :menu ("Image" "Adjustments")
   :mode edit)
 (:id "image.adjustments.hdrToning"
   :ko "HDR 토닝"
   :menu ("Image" "Adjustments")
   :mode edit)

 ;; ---- Layer (레이어)
 (:id "layer.new.layer"
   :ko "새 레이어"
   :menu ("Layer" "New")
   :keys (:mac "s-N" :cua "C-S-n")
   :context (layer-row canvas)
   :strip t
   :mode edit)
 (:id "layer.new.group"
   :ko "새 그룹"
   :menu ("Layer" "New")
   :context (layer-row)
   :mode edit)
 (:id "layer.new.groupFromLayers"
   :ko "레이어에서 새 그룹"
   :menu ("Layer" "New")
   :context (layer-row)
   :mode edit)
 (:id "layer.new.layerViaCopy"
   :ko "복사로 새 레이어"
   :menu ("Layer" "New")
   :keys (:mac "s-j" :cua "C-j")
   :context (selection layer-row)
   :mode edit)
 (:id "layer.new.layerViaCut"
   :ko "잘라내기로 새 레이어"
   :menu ("Layer" "New")
   :keys (:mac "s-J" :cua "C-S-j")
   :context (selection)
   :mode edit)
 (:id "layer.new.layerFromBackground"
   :ko "배경에서 레이어로"
   :menu ("Layer" "New")
   :mode edit)
 (:id "layer.new.backgroundFromLayer"
   :ko "레이어에서 배경으로"
   :menu ("Layer" "New")
   :mode edit)
 (:id "layer.duplicate"
   :ko "레이어 복제"
   :menu ("Layer")
   :context (layer-row)
   :mode edit)
 (:id "layer.delete"
   :ko "레이어 삭제"
   :menu ("Layer")
   :keys (:emacs "C-c C-d")
   :context (layer-row)
   :mode edit)
 (:id "layer.renameLayer"
   :ko "레이어 이름 바꾸기"
   :menu ("Layer")
   :keys (:emacs "C-c C-r")
   :context (layer-row)
   :mode edit)
 (:id "layer.setProps"
   :ko "레이어 속성"
   :menu ("Layer")
   :context (layer-row)
   :mode edit)
 (:id "layer.select"
   :ko "레이어 선택"
   :menu ("Layer")
   :context (layer-row)
   :mode both)
 (:id "layer.moveTo"
   :ko "레이어 이동 (순서)"
   :menu ("Layer" "Arrange")
   :mode edit)
 (:id "layer.arrange.bringToFront"
   :ko "맨 앞으로 가져오기"
   :menu ("Layer" "Arrange")
   :keys (:mac "S-s-]" :cua "C-S-]")
   :context (layer-row)
   :mode edit)
 (:id "layer.arrange.bringForward"
   :ko "앞으로 가져오기"
   :menu ("Layer" "Arrange")
   :keys (:mac "s-]" :cua "C-]")
   :context (layer-row)
   :mode edit)
 (:id "layer.arrange.sendBackward"
   :ko "뒤로 보내기"
   :menu ("Layer" "Arrange")
   :keys (:mac "s-[" :cua "C-[")
   :context (layer-row)
   :mode edit)
 (:id "layer.arrange.sendToBack"
   :ko "맨 뒤로 보내기"
   :menu ("Layer" "Arrange")
   :keys (:mac "S-s-[" :cua "C-S-[")
   :context (layer-row)
   :mode edit)
 (:id "layer.arrange.reverse"
   :ko "레이어 순서 반전"
   :menu ("Layer" "Arrange")
   :mode edit)
 (:id "layer.selectAbove"
   :ko "위쪽 레이어 선택"
   :menu ("Layer")
   :mode both)
 (:id "layer.selectBelow"
   :ko "아래쪽 레이어 선택"
   :menu ("Layer")
   :mode both)
 (:id "layer.selectTop"
   :ko "맨 위 레이어 선택"
   :menu ("Layer")
   :mode both)
 (:id "layer.selectBottom"
   :ko "맨 아래 레이어 선택"
   :menu ("Layer")
   :mode both)
 (:id "layer.hideLayers"
   :ko "레이어 숨기기"
   :menu ("Layer")
   :keys (:mac "s-," :cua "C-,")
   :context (layer-row)
   :mode edit)
 (:id "layer.showLayers"
   :ko "레이어 표시"
   :menu ("Layer")
   :context (layer-row)
   :mode edit)
 (:id "layer.showOnly"
   :ko "이 레이어만 표시"
   :menu ("Layer")
   :context (layer-row)
   :mode edit)
 (:id "layer.groupLayers"
   :ko "레이어 그룹화"
   :menu ("Layer")
   :keys (:mac "s-g" :cua "C-g")
   :context (layer-row)
   :mode edit)
 (:id "layer.ungroupLayers"
   :ko "레이어 그룹 해제"
   :menu ("Layer")
   :keys (:mac "s-G" :cua "C-S-g")
   :context (layer-row)
   :mode edit)
 (:id "layer.mergeDown"
   :ko "아래 레이어와 병합"
   :menu ("Layer")
   :context (layer-row)
   :mode edit)
 (:id "layer.mergeLayers"
   :ko "레이어 병합"
   :menu ("Layer")
   :keys (:mac "s-e" :cua "C-e")
   :context (layer-row)
   :mode edit)
 (:id "layer.mergeVisible"
   :ko "보이는 레이어 병합"
   :menu ("Layer")
   :keys (:mac "s-E" :cua "C-S-e")
   :mode edit)
 (:id "layer.flattenImage"
   :ko "이미지 병합"
   :menu ("Layer")
   :mode edit)
 (:id "layer.stampVisible"
   :ko "보이는 레이어를 새 레이어로 병합"
   :menu ("Layer")
   :keys (:mac "M-s-E" :cua "C-M-S-e")
   :mode edit)
 (:id "layer.lockLayers"
   :ko "레이어 잠그기"
   :menu ("Layer")
   :keys (:mac "s-/" :cua "C-/")
   :context (layer-row)
   :mode edit)
 (:id "layer.setLabelColor"
   :ko "레이어 색상 라벨"
   :menu ("Layer")
   :context (layer-row)
   :mode edit)
 (:id "layer.createClippingMask"
   :ko "클리핑 마스크 만들기"
   :menu ("Layer")
   :keys (:mac "M-s-g" :cua "C-M-g")
   :context (layer-row)
   :mode edit)
 (:id "layer.releaseClippingMask"
   :ko "클리핑 마스크 해제"
   :menu ("Layer")
   :context (layer-row)
   :mode edit)
 (:id "layer.layerMask.revealAll"
   :ko "레이어 마스크: 모두 나타내기"
   :menu ("Layer" "Layer Mask")
   :context (layer-row)
   :mode edit)
 (:id "layer.layerMask.hideAll"
   :ko "레이어 마스크: 모두 가리기"
   :menu ("Layer" "Layer Mask")
   :context (layer-row)
   :mode edit)
 (:id "layer.layerMask.revealSelection"
   :ko "레이어 마스크: 선택 영역 나타내기"
   :menu ("Layer" "Layer Mask")
   :context (selection)
   :mode edit)
 (:id "layer.layerMask.hideSelection"
   :ko "레이어 마스크: 선택 영역 가리기"
   :menu ("Layer" "Layer Mask")
   :context (selection)
   :mode edit)
 (:id "layer.layerMask.delete"
   :ko "레이어 마스크 삭제"
   :menu ("Layer" "Layer Mask")
   :context (layer-row)
   :mode edit)
 (:id "layer.layerMask.apply"
   :ko "레이어 마스크 적용"
   :menu ("Layer" "Layer Mask")
   :context (layer-row)
   :mode edit)
 (:id "layer.newFillLayer.solidColor"
   :ko "단색 칠 레이어"
   :menu ("Layer" "New Fill Layer")
   :mode edit)
 (:id "layer.newFillLayer.gradient"
   :ko "그레이디언트 칠 레이어"
   :menu ("Layer" "New Fill Layer")
   :mode edit)
 (:id "layer.newAdjustmentLayer.brightnessContrast"
   :ko "명도/대비 조정 레이어"
   :menu ("Layer" "New Adjustment Layer")
   :mode edit)
 (:id "layer.newAdjustmentLayer.levels"
   :ko "레벨 조정 레이어"
   :menu ("Layer" "New Adjustment Layer")
   :mode edit)
 (:id "layer.newAdjustmentLayer.curves"
   :ko "곡선 조정 레이어"
   :menu ("Layer" "New Adjustment Layer")
   :mode edit)
 (:id "layer.newAdjustmentLayer.exposure"
   :ko "노출 조정 레이어"
   :menu ("Layer" "New Adjustment Layer")
   :mode edit)
 (:id "layer.newAdjustmentLayer.vibrance"
   :ko "활기 조정 레이어"
   :menu ("Layer" "New Adjustment Layer")
   :mode edit)
 (:id "layer.newAdjustmentLayer.hueSaturation"
   :ko "색조/채도 조정 레이어"
   :menu ("Layer" "New Adjustment Layer")
   :mode edit)
 (:id "layer.newAdjustmentLayer.colorBalance"
   :ko "색상 균형 조정 레이어"
   :menu ("Layer" "New Adjustment Layer")
   :mode edit)
 (:id "layer.newAdjustmentLayer.blackWhite"
   :ko "흑백 조정 레이어"
   :menu ("Layer" "New Adjustment Layer")
   :mode edit)
 (:id "layer.newAdjustmentLayer.photoFilter"
   :ko "포토 필터 조정 레이어"
   :menu ("Layer" "New Adjustment Layer")
   :mode edit)
 (:id "layer.newAdjustmentLayer.channelMixer"
   :ko "채널 혼합 조정 레이어"
   :menu ("Layer" "New Adjustment Layer")
   :mode edit)
 (:id "layer.newAdjustmentLayer.invert"
   :ko "반전 조정 레이어"
   :menu ("Layer" "New Adjustment Layer")
   :mode edit)
 (:id "layer.newAdjustmentLayer.posterize"
   :ko "포스터화 조정 레이어"
   :menu ("Layer" "New Adjustment Layer")
   :mode edit)
 (:id "layer.newAdjustmentLayer.threshold"
   :ko "한계값 조정 레이어"
   :menu ("Layer" "New Adjustment Layer")
   :mode edit)
 (:id "layer.newAdjustmentLayer.gradientMap"
   :ko "그레이디언트 맵 조정 레이어"
   :menu ("Layer" "New Adjustment Layer")
   :mode edit)
 (:id "layer.newAdjustmentLayer.selectiveColor"
   :ko "선택 가능한 색상 조정 레이어"
   :menu ("Layer" "New Adjustment Layer")
   :mode edit)
 (:id "layer.layerStyle.dropShadow"
   :ko "드롭 섀도"
   :menu ("Layer" "Layer Style")
   :context (layer-row)
   :mode edit)
 (:id "layer.layerStyle.innerShadow"
   :ko "내부 섀도"
   :menu ("Layer" "Layer Style")
   :context (layer-row)
   :mode edit)
 (:id "layer.layerStyle.outerGlow"
   :ko "외부 광선"
   :menu ("Layer" "Layer Style")
   :context (layer-row)
   :mode edit)
 (:id "layer.layerStyle.innerGlow"
   :ko "내부 광선"
   :menu ("Layer" "Layer Style")
   :context (layer-row)
   :mode edit)
 (:id "layer.layerStyle.stroke"
   :ko "획"
   :menu ("Layer" "Layer Style")
   :context (layer-row)
   :mode edit)
 (:id "layer.layerStyle.colorOverlay"
   :ko "색상 오버레이"
   :menu ("Layer" "Layer Style")
   :context (layer-row)
   :mode edit)
 (:id "layer.layerStyle.bevelEmboss"
   :ko "경사와 엠보스"
   :menu ("Layer" "Layer Style")
   :context (layer-row)
   :mode edit)
 (:id "layer.layerStyle.clear"
   :ko "레이어 스타일 지우기"
   :menu ("Layer" "Layer Style")
   :context (layer-row)
   :mode edit)
 (:id "layer.rasterize.layer"
   :ko "레이어 래스터화"
   :menu ("Layer" "Rasterize")
   :context (layer-row)
   :mode edit)
 (:id "layer.translate"
   :ko "레이어 이동"
   :menu ("Layer")
   :mode edit)
 (:id "layer.align.leftEdges"
   :ko "왼쪽 가장자리 정렬"
   :menu ("Layer" "Align")
   :mode edit)
 (:id "layer.align.horizontalCenters"
   :ko "가로 가운데 정렬"
   :menu ("Layer" "Align")
   :mode edit)
 (:id "layer.align.rightEdges"
   :ko "오른쪽 가장자리 정렬"
   :menu ("Layer" "Align")
   :mode edit)
 (:id "layer.align.topEdges"
   :ko "위쪽 가장자리 정렬"
   :menu ("Layer" "Align")
   :mode edit)
 (:id "layer.align.verticalCenters"
   :ko "세로 가운데 정렬"
   :menu ("Layer" "Align")
   :mode edit)
 (:id "layer.align.bottomEdges"
   :ko "아래쪽 가장자리 정렬"
   :menu ("Layer" "Align")
   :mode edit)
 (:id "layer.removeBackground"
   :ko "배경 제거"
   :menu ("Layer")
   :mode edit)
 (:id "layer.matting.defringe"
   :ko "매팅: 가장자리 정리"
   :menu ("Layer" "Matting")
   :mode edit)
 (:id "layer.smartObjects.convertToSmartObject"
   :ko "스마트 오브젝트로 변환"
   :menu ("Layer" "Smart Objects")
   :context (layer-row)
   :mode edit)
 (:id "layer.smartObjects.rasterize"
   :ko "스마트 오브젝트 래스터화"
   :menu ("Layer" "Smart Objects")
   :context (layer-row)
   :mode edit)

 ;; ---- Select (선택)
 (:id "select.all"
   :ko "모두 선택"
   :menu ("Select")
   :keys (:emacs "C-x h" :mac "s-a" :cua "C-a")
   :context (canvas)
   :mode both)
 (:id "select.deselect"
   :ko "선택 해제"
   :menu ("Select")
   :keys (:emacs "C-c C-j" :mac "s-d" :cua "C-d")
   :context (selection)
   :mode both)
 (:id "select.reselect"
   :ko "다시 선택"
   :menu ("Select")
   :keys (:mac "s-D" :cua "C-S-d")
   :mode both)
 (:id "select.inverse"
   :ko "선택 영역 반전"
   :menu ("Select")
   :keys (:mac "s-I" :cua "C-S-i")
   :context (selection)
   :mode both)
 (:id "select.rect"
   :ko "사각형 선택"
   :menu ("Select")
   :mode both)
 (:id "select.lasso"
   :ko "올가미 선택"
   :menu ("Select")
   :mode both)
 (:id "select.magicWand"
   :ko "마술봉 선택"
   :menu ("Select")
   :mode both)
 (:id "select.colorRange"
   :ko "색상 범위"
   :menu ("Select")
   :mode both)
 (:id "select.subject"
   :ko "피사체 선택"
   :menu ("Select")
   :mode both)
 (:id "select.sky"
   :ko "하늘 선택"
   :menu ("Select")
   :mode both)
 (:id "select.object"
   :ko "개체 선택"
   :menu ("Select")
   :mode both)
 (:id "select.quick"
   :ko "빠른 선택"
   :menu ("Select")
   :mode both)
 (:id "select.brush"
   :ko "브러시로 선택"
   :menu ("Select")
   :mode both)
 (:id "select.grow"
   :ko "선택 영역 확대"
   :menu ("Select")
   :context (selection)
   :mode both)
 (:id "select.similar"
   :ko "유사 영역 선택"
   :menu ("Select")
   :context (selection)
   :mode both)
 (:id "select.modify.border"
   :ko "경계 (선택 영역 수정)"
   :menu ("Select" "Modify")
   :context (selection)
   :mode both)
 (:id "select.modify.smooth"
   :ko "매끄럽게 (선택 영역 수정)"
   :menu ("Select" "Modify")
   :context (selection)
   :mode both)
 (:id "select.modify.expand"
   :ko "확장 (선택 영역 수정)"
   :menu ("Select" "Modify")
   :context (selection)
   :mode both)
 (:id "select.modify.contract"
   :ko "축소 (선택 영역 수정)"
   :menu ("Select" "Modify")
   :context (selection)
   :mode both)
 (:id "select.modify.feather"
   :ko "페더 (선택 영역 수정)"
   :menu ("Select" "Modify")
   :keys (:mac "M-s-d" :cua "C-M-d")
   :context (selection)
   :mode both)
 (:id "select.allLayers"
   :ko "모든 레이어 선택"
   :menu ("Select")
   :keys (:mac "M-s-a" :cua "C-M-a")
   :mode both)
 (:id "select.deselectLayers"
   :ko "레이어 선택 해제"
   :menu ("Select")
   :mode both)
 (:id "select.editInQuickMaskMode"
   :ko "퀵 마스크 모드"
   :menu ("Select")
   :mode edit)
 (:id "select.saveSelection"
   :ko "선택 영역 저장"
   :menu ("Select")
   :mode edit)
 (:id "select.loadSelection"
   :ko "선택 영역 불러오기"
   :menu ("Select")
   :mode both)
 (:id "select.float"
   :ko "선택 영역 띄우기"
   :menu ("Select")
   :context (selection)
   :mode edit)
 (:id "select.drop"
   :ko "띄운 선택 영역 놓기"
   :menu ("Select")
   :mode edit)

 ;; ---- Filter (필터)
 (:id "filter.blur.gaussianBlur"
   :ko "가우시안 흐림 효과"
   :menu ("Filter" "Blur")
   :strip t
   :mode edit)
 (:id "filter.blur.boxBlur"
   :ko "상자 흐림 효과"
   :menu ("Filter" "Blur")
   :mode edit)
 (:id "filter.blur.motionBlur"
   :ko "동작 흐림 효과"
   :menu ("Filter" "Blur")
   :mode edit)
 (:id "filter.blur.radialBlur"
   :ko "방사 흐림 효과"
   :menu ("Filter" "Blur")
   :mode edit)
 (:id "filter.blur.surfaceBlur"
   :ko "표면 흐림 효과"
   :menu ("Filter" "Blur")
   :mode edit)
 (:id "filter.blur.blur"
   :ko "흐림 효과"
   :menu ("Filter" "Blur")
   :mode edit)
 (:id "filter.blur.blurMore"
   :ko "더 흐리게"
   :menu ("Filter" "Blur")
   :mode edit)
 (:id "filter.blur.average"
   :ko "평균"
   :menu ("Filter" "Blur")
   :mode edit)
 (:id "filter.sharpen.unsharpMask"
   :ko "언샵 마스크"
   :menu ("Filter" "Sharpen")
   :strip t
   :mode edit)
 (:id "filter.sharpen.smartSharpen"
   :ko "스마트 샤픈"
   :menu ("Filter" "Sharpen")
   :mode edit)
 (:id "filter.sharpen.sharpen"
   :ko "선명하게"
   :menu ("Filter" "Sharpen")
   :mode edit)
 (:id "filter.sharpen.sharpenMore"
   :ko "더 선명하게"
   :menu ("Filter" "Sharpen")
   :mode edit)
 (:id "filter.sharpen.sharpenEdges"
   :ko "가장자리 선명하게"
   :menu ("Filter" "Sharpen")
   :mode edit)
 (:id "filter.noise.addNoise"
   :ko "노이즈 추가"
   :menu ("Filter" "Noise")
   :mode edit)
 (:id "filter.noise.reduceNoise"
   :ko "노이즈 감소"
   :menu ("Filter" "Noise")
   :mode edit)
 (:id "filter.noise.median"
   :ko "중간값"
   :menu ("Filter" "Noise")
   :mode edit)
 (:id "filter.noise.despeckle"
   :ko "먼지 제거"
   :menu ("Filter" "Noise")
   :mode edit)
 (:id "filter.noise.dustAndScratches"
   :ko "먼지와 스크래치"
   :menu ("Filter" "Noise")
   :mode edit)
 (:id "filter.pixelate.mosaic"
   :ko "모자이크"
   :menu ("Filter" "Pixelate")
   :mode edit)
 (:id "filter.pixelate.crystallize"
   :ko "수정화"
   :menu ("Filter" "Pixelate")
   :mode edit)
 (:id "filter.pixelate.pointillize"
   :ko "점묘화"
   :menu ("Filter" "Pixelate")
   :mode edit)
 (:id "filter.stylize.emboss"
   :ko "엠보스"
   :menu ("Filter" "Stylize")
   :mode edit)
 (:id "filter.stylize.findEdges"
   :ko "가장자리 찾기"
   :menu ("Filter" "Stylize")
   :mode edit)
 (:id "filter.stylize.solarize"
   :ko "태양광 효과"
   :menu ("Filter" "Stylize")
   :mode edit)
 (:id "filter.stylize.oilPaint"
   :ko "유화"
   :menu ("Filter" "Stylize")
   :mode edit)
 (:id "filter.distort.twirl"
   :ko "돌리기"
   :menu ("Filter" "Distort")
   :mode edit)
 (:id "filter.distort.pinch"
   :ko "오목 렌즈"
   :menu ("Filter" "Distort")
   :mode edit)
 (:id "filter.distort.spherize"
   :ko "구형화"
   :menu ("Filter" "Distort")
   :mode edit)
 (:id "filter.distort.wave"
   :ko "파형"
   :menu ("Filter" "Distort")
   :mode edit)
 (:id "filter.distort.ripple"
   :ko "물결"
   :menu ("Filter" "Distort")
   :mode edit)
 (:id "filter.other.highPass"
   :ko "하이 패스"
   :menu ("Filter" "Other")
   :mode edit)
 (:id "filter.other.offset"
   :ko "오프셋"
   :menu ("Filter" "Other")
   :mode edit)
 (:id "filter.render.clouds"
   :ko "구름 효과"
   :menu ("Filter" "Render")
   :mode edit)
 (:id "filter.render.differenceClouds"
   :ko "구름 효과 2"
   :menu ("Filter" "Render")
   :mode edit)
 (:id "filter.lastFilter"
   :ko "마지막 필터"
   :menu ("Filter")
   :keys (:mac "M-s-f" :cua "C-M-f")
   :mode edit)

 ;; ---- Tools (도구)
 (:id "tools.setColors"
   :ko "전경색/배경색 설정"
   :menu ("Tools")
   :mode edit)
 (:id "tools.swapColors"
   :ko "전경색/배경색 교체"
   :menu ("Tools")
   :keys (:emacs "x")
   :mode edit)
 (:id "tools.defaultColors"
   :ko "기본 전경색/배경색"
   :menu ("Tools")
   :keys (:emacs "d")
   :mode edit)
 (:id "tools.setBrush"
   :ko "브러시 설정"
   :menu ("Tools")
   :mode edit)
 (:id "tools.increaseBrushSize"
   :ko "브러시 크기 늘리기"
   :menu ("Tools")
   :keys (:emacs "]")
   :mode edit)
 (:id "tools.decreaseBrushSize"
   :ko "브러시 크기 줄이기"
   :menu ("Tools")
   :keys (:emacs "[")
   :mode edit)
 (:id "paint.stroke"
   :ko "브러시 획"
   :menu ("Tools")
   :mode edit)
 (:id "paint.bucket"
   :ko "페인트 통"
   :menu ("Tools")
   :mode edit)
 (:id "paint.gradient"
   :ko "그레이디언트"
   :menu ("Tools")
   :mode edit)
 (:id "paint.redEye"
   :ko "적목 현상 제거"
   :menu ("Tools")
   :mode edit)
 (:id "paint.pencil"
   :ko "연필"
   :menu ("Tools")
   :mode edit)

 ;; ---- History and document (작업 내역)
 (:id "history.stepBackward"
   :ko "한 단계 뒤로"
   :menu ("Edit")
   :mode edit)
 (:id "history.stepForward"
   :ko "한 단계 앞으로"
   :menu ("Edit")
   :keys (:mac "M-s-Z" :cua "C-M-S-z")
   :mode edit)
 (:id "history.newSnapshot"
   :ko "새 스냅숏"
   :menu ("Edit")
   :mode edit)
 (:id "history.selectSnapshot"
   :ko "스냅숏 선택"
   :menu ("Edit")
   :mode edit)
 (:id "history.selectState"
   :ko "작업 내역 상태로 이동"
   :menu ("Edit")
   :mode edit)
 (:id "history.clear"
   :ko "작업 내역 지우기"
   :menu ("Edit")
   :mode edit)
 (:id "document.pixel"
   :ko "픽셀 값 읽기"
   :menu ("Image" "Analysis")
   :mode both)
 (:id "document.sampleColor"
   :ko "색상 표본"
   :menu ("Image" "Analysis")
   :mode both)
 (:id "document.inspect"
   :ko "문서 점검"
   :menu ("Image" "Analysis")
   :mode both)

 ;; ---- View and tools of the Emacs window (보기)
 (:id "ui.zoom-in"
   :ko "확대"
   :en "Zoom in"
   :menu ("View" "Zoom")
   :keys (:emacs "+" :mac "s-=" :cua "C-=" :view "=")
   :evil (:motion "+")
   :context (canvas)
   :strip t
   :mode both)
 (:id "ui.zoom-out"
   :ko "축소"
   :en "Zoom out"
   :menu ("View" "Zoom")
   :keys (:emacs "-" :mac "s--" :cua "C--")
   :evil (:motion "-")
   :context (canvas)
   :strip t
   :mode both)
 (:id "ui.zoom-reset"
   :ko "실제 픽셀 (100%)"
   :en "Actual pixels (100%)"
   :menu ("View" "Zoom")
   :keys (:emacs "1" :mac "s-1" :cua "C-1")
   :evil (:motion "g 1")
   :mode both)
 (:id "ui.zoom-set"
   :ko "확대/축소 비율 지정"
   :en "Set zoom…"
   :menu ("View" "Zoom")
   :keys (:emacs "Z")
   :mode both)
 (:id "ui.fit-window"
   :ko "화면 크기에 맞추기"
   :en "Fit on screen"
   :menu ("View" "Zoom")
   :keys (:emacs "0" :mac "s-0" :cua "C-0")
   :evil (:motion "=")
   :strip t
   :mode both)
 (:id "ui.fit-width"
   :ko "너비에 맞추기"
   :en "Fit width"
   :menu ("View" "Zoom")
   :keys (:emacs "W")
   :evil (:motion "g w")
   :mode both)
 (:id "ui.scroll-line-down"
   :ko "아래로 스크롤"
   :en "Scroll down"
   :menu ("View")
   :keys (:emacs "j")
   :evil (:motion "j")
   :mode view)
 (:id "ui.scroll-line-up"
   :ko "위로 스크롤"
   :en "Scroll up"
   :menu ("View")
   :keys (:emacs "k")
   :evil (:motion "k")
   :mode view)
 (:id "ui.scroll-left"
   :ko "왼쪽으로 스크롤"
   :en "Scroll left"
   :menu ("View")
   :keys (:emacs "h")
   :evil (:motion "h")
   :mode view)
 (:id "ui.scroll-right"
   :ko "오른쪽으로 스크롤"
   :en "Scroll right"
   :menu ("View")
   :keys (:emacs "l")
   :evil (:motion "l")
   :mode view)
 (:id "ui.scroll-down-page"
   :ko "한 화면 아래로"
   :en "Page down"
   :menu ("View")
   :keys (:emacs "SPC" :office "<next>")
   :evil (:motion "C-f")
   :mode both)
 (:id "ui.scroll-up-page"
   :ko "한 화면 위로"
   :en "Page up"
   :menu ("View")
   :keys (:emacs "DEL" :office "<prior>")
   :evil (:motion "C-b")
   :mode both)
 (:id "ui.center-image"
   :ko "이미지 가운데로"
   :en "Center image"
   :menu ("View")
   :keys (:emacs "c")
   :evil (:motion "g c")
   :mode view)
 (:id "ui.rotate-view-right"
   :ko "보기 오른쪽으로 회전"
   :en "Rotate view right"
   :menu ("View" "Rotate View")
   :keys (:emacs "r" :mac "M-S-s-.")
   :evil (:motion "g r")
   :mode view)
 (:id "ui.rotate-view-left"
   :ko "보기 왼쪽으로 회전"
   :en "Rotate view left"
   :menu ("View" "Rotate View")
   :keys (:emacs "R")
   :evil (:motion "g R")
   :mode view)
 (:id "ui.rotate-view-reset"
   :ko "보기 회전 초기화"
   :en "Reset view rotation"
   :menu ("View" "Rotate View")
   :mode both)
 (:id "ui.toggle-dark"
   :ko "어두운 배경 전환"
   :en "Toggle dark background"
   :menu ("View")
   :keys (:emacs "C-c C-b")
   :evil (:motion "g b")
   :mode both)
 (:id "ui.layers-panel"
   :ko "레이어 패널"
   :en "Layers panel"
   :menu ("Window")
   :keys (:emacs "C-c C-l" :office "<f7>")
   :evil (:motion "g l")
   :strip t
   :mode both)
 (:id "ui.properties-pane"
   :ko "속성 창"
   :en "Properties Pane"
   :menu ("Window")
   :keys (:emacs "C-c C-e")
   :evil (:motion "g p")
   :mode both)
 (:id "ui.histogram-panel"
   :ko "히스토그램 패널"
   :en "Histogram panel"
   :menu ("Window")
   :keys (:emacs "C-c C-g")
   :evil (:motion "g h")
   :mode both)
 (:id "ui.show-layout"
   :ko "이미지 작업 화면 배치"
   :en "Image layout"
   :menu ("Window")
   :keys (:emacs "C-c C-w")
   :mode both)
 (:id "ui.copy-image"
   :ko "이미지 복사"
   :en "Copy image to the clipboard"
   :menu ("Edit")
   :mode both)
 (:id "ui.edit-in-photo-mode"
   :ko "이 이미지를 사진 편집 모드로 열기"
   :en "Open this image for editing"
   :menu ("File")
   :mode both)
 (:id "ui.tool-pan"
   :ko "손 도구 (이동)"
   :en "Hand tool"
   :menu ("Tools")
   :keys (:emacs "h")
   :strip t
   :mode edit)
 (:id "ui.tool-zoom"
   :ko "돋보기 도구"
   :en "Zoom tool"
   :menu ("Tools")
   :keys (:emacs "z")
   :mode edit)
 (:id "ui.tool-move"
   :ko "이동 도구"
   :en "Move tool"
   :menu ("Tools")
   :keys (:emacs "v")
   :strip t
   :mode edit)
 (:id "ui.tool-marquee"
   :ko "사각형 선택 도구"
   :en "Rectangular marquee tool"
   :menu ("Tools")
   :keys (:emacs "m")
   :strip t
   :mode edit)
 (:id "ui.tool-ellipse"
   :ko "원형 선택 도구"
   :en "Elliptical marquee tool"
   :menu ("Tools")
   :keys (:emacs "e")
   :mode edit)
 (:id "ui.tool-lasso"
   :ko "올가미 도구"
   :en "Lasso tool"
   :menu ("Tools")
   :keys (:emacs "l")
   :strip t
   :mode edit)
 (:id "ui.tool-wand"
   :ko "마술봉 도구"
   :en "Magic wand tool"
   :menu ("Tools")
   :keys (:emacs "w")
   :strip t
   :mode edit)
 (:id "ui.tool-crop"
   :ko "자르기 도구"
   :en "Crop tool"
   :menu ("Tools")
   :keys (:emacs "c")
   :strip t
   :mode edit)
 (:id "ui.tool-brush"
   :ko "브러시 도구"
   :en "Brush tool"
   :menu ("Tools")
   :keys (:emacs "b")
   :strip t
   :mode edit)
 (:id "ui.tool-eraser"
   :ko "지우개 도구"
   :en "Eraser tool"
   :menu ("Tools")
   :keys (:emacs "E")
   :mode edit)
 (:id "ui.tool-bucket"
   :ko "페인트 통 도구"
   :en "Paint bucket tool"
   :menu ("Tools")
   :keys (:emacs "g")
   :mode edit)
 (:id "ui.tool-eyedropper"
   :ko "스포이트 도구"
   :en "Eyedropper tool"
   :menu ("Tools")
   :keys (:emacs "i")
   :strip t
   :mode edit)
 (:id "ui.apply-crop"
   :ko "자르기 적용"
   :en "Apply crop"
   :menu ("Image")
   :keys (:emacs "RET")
   :mode edit)
 (:id "ui.cancel-tool"
   :ko "도구 작업 취소"
   :en "Cancel tool action"
   :menu ("Tools")
   :keys (:emacs "C-c C-c")
   :mode edit)
 (:id "ui.run-command"
   :ko "엔진 명령 실행…"
   :en "Run any engine command…"
   :menu ("Tools")
   :keys (:emacs "C-c C-a")
   :mode both)
 (:id "layer.layerMask.moveTo" :hidden "layer operation beyond the panel commands")
 (:id "layer.mergeGroup" :hidden "layer operation beyond the panel commands")
 (:id "layer.setAdjustment" :hidden "layer operation beyond the panel commands")
 (:id "layer.replaceAdjustment" :hidden "layer operation beyond the panel commands")
 (:id "session.inspect" :hidden "engine session control")
 (:id "document.activate" :hidden "document management of the desktop app")
 (:id "document.move" :hidden "document management of the desktop app")
 (:id "command.list" :hidden "engine command catalogue query")
 (:id "layer.newAdjustmentLayer.colorLookup" :hidden "layer operation beyond the panel commands")
 (:id "image.adjustments.colorLookup" :hidden "image operation beyond the commands offered")
 (:id "layer.layerStyle.gradientOverlay" :hidden "layer style management beyond the common effects")
 (:id "layer.layerStyle.patternOverlay" :hidden "layer style management beyond the common effects")
 (:id "layer.layerStyle.satin" :hidden "layer style management beyond the common effects")
 (:id "layer.layerStyle.replace" :hidden "layer style management beyond the common effects")
 (:id "layer.layerStyle.makeDefault" :hidden "layer style management beyond the common effects")
 (:id "layer.layerStyle.defaultFor" :hidden "layer style management beyond the common effects")
 (:id "layer.layerStyle.contours.list" :hidden "layer style management beyond the common effects")
 (:id "layer.layerStyle.contours.new" :hidden "layer style management beyond the common effects")
 (:id "layer.layerStyle.contours.delete" :hidden "layer style management beyond the common effects")
 (:id "layer.layerStyle.contours.load" :hidden "layer style management beyond the common effects")
 (:id "layer.layerStyle.contours.save" :hidden "layer style management beyond the common effects")
 (:id "layer.list" :hidden "layer operation beyond the panel commands")
 (:id "filter.distort.polarCoordinates" :hidden "filter beyond the common ones offered")
 (:id "filter.other.minimum" :hidden "filter beyond the common ones offered")
 (:id "filter.other.maximum" :hidden "filter beyond the common ones offered")
 (:id "filter.pixelate.colorHalftone" :hidden "filter beyond the common ones offered")
 (:id "filter.pixelate.facet" :hidden "filter beyond the common ones offered")
 (:id "filter.pixelate.fragment" :hidden "filter beyond the common ones offered")
 (:id "filter.pixelate.mezzotint" :hidden "filter beyond the common ones offered")
 (:id "filter.stylize.diffuse" :hidden "filter beyond the common ones offered")
 (:id "filter.stylize.extrude" :hidden "filter beyond the common ones offered")
 (:id "filter.stylize.tiles" :hidden "filter beyond the common ones offered")
 (:id "filter.stylize.traceContour" :hidden "filter beyond the common ones offered")
 (:id "filter.stylize.wind" :hidden "filter beyond the common ones offered")
 (:id "filter.distort.displace" :hidden "filter beyond the common ones offered")
 (:id "filter.distort.shear" :hidden "filter beyond the common ones offered")
 (:id "filter.distort.zigZag" :hidden "filter beyond the common ones offered")
 (:id "filter.render.fibers" :hidden "filter beyond the common ones offered")
 (:id "filter.render.lensFlare" :hidden "filter beyond the common ones offered")
 (:id "filter.render.lightingEffects" :hidden "filter beyond the common ones offered")
 (:id "filter.render.relight" :hidden "filter beyond the common ones offered")
 (:id "filter.blur.smartBlur" :hidden "filter beyond the common ones offered")
 (:id "filter.blur.lensBlur" :hidden "filter beyond the common ones offered")
 (:id "filter.blur.shapeBlur" :hidden "filter beyond the common ones offered")
 (:id "filter.blurGallery.tiltShift" :hidden "Blur Gallery needs on-canvas controls")
 (:id "filter.blurGallery.irisBlur" :hidden "Blur Gallery needs on-canvas controls")
 (:id "filter.blurGallery.fieldBlur" :hidden "Blur Gallery needs on-canvas controls")
 (:id "filter.blurGallery.spinBlur" :hidden "Blur Gallery needs on-canvas controls")
 (:id "filter.blurGallery.pathBlur" :hidden "Blur Gallery needs on-canvas controls")
 (:id "filter.other.custom" :hidden "filter beyond the common ones offered")
 (:id "filter.other.hsbHsl" :hidden "filter beyond the common ones offered")
 (:id "filter.video.deInterlace" :hidden "filter beyond the common ones offered")
 (:id "filter.video.ntscColors" :hidden "filter beyond the common ones offered")
 (:id "filter.other.colorToAlpha" :hidden "filter beyond the common ones offered")
 (:id "filter.filterGallery" :hidden "filter beyond the common ones offered")
 (:id "filter.gallery.coloredPencil" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.cutout" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.dryBrush" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.filmGrain" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.fresco" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.neonGlow" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.paintDaubs" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.paletteKnife" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.plasticWrap" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.posterEdges" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.roughPastels" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.smudgeStick" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.sponge" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.underpainting" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.watercolor" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.accentedEdges" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.angledStrokes" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.crosshatch" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.darkStrokes" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.inkOutlines" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.spatter" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.sprayedStrokes" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.sumiE" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.diffuseGlow" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.glass" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.oceanRipple" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.basRelief" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.chalkCharcoal" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.charcoal" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.chrome" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.conteCrayon" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.graphicPen" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.halftonePattern" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.notePaper" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.photocopy" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.plaster" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.reticulation" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.stamp" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.tornEdges" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.waterPaper" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.glowingEdges" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.craquelure" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.grain" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.mosaicTiles" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.patchwork" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.stainedGlass" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "filter.gallery.texturizer" :hidden "Filter Gallery effects of the desktop dialog")
 (:id "gradient.fill.create" :hidden "gradient preset management of the desktop panel")
 (:id "gradient.fill.set" :hidden "gradient preset management of the desktop panel")
 (:id "gradient.fill.stop" :hidden "gradient preset management of the desktop panel")
 (:id "gradient.fill.get" :hidden "gradient preset management of the desktop panel")
 (:id "layer.fill.solidColor.set" :hidden "layer operation beyond the panel commands")
 (:id "layer.fill.pattern.set" :hidden "layer operation beyond the panel commands")
 (:id "type.create" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.edit" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.setStyle" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.rasterize" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.info" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.fonts" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.increaseSize" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.decreaseSize" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.increaseSizeMore" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.decreaseSizeMore" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.createSelection" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "shape.create" :hidden "vector shape drawing needs pointer tools that photo mode does not provide")
 (:id "shape.edit" :hidden "vector shape drawing needs pointer tools that photo mode does not provide")
 (:id "shape.info" :hidden "vector shape drawing needs pointer tools that photo mode does not provide")
 (:id "shape.rasterize" :hidden "vector shape drawing needs pointer tools that photo mode does not provide")
 (:id "path.list" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.info" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.set" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.delete" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.transform" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.clippingPath.set" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.clippingPath.clear" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.style.copyFill" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.style.copyStroke" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.style.pasteFill" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.style.pasteStroke" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.rename" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.toSelection" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.addToSelection" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.subtractFromSelection" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.intersectWithSelection" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.toShape" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "select.toWorkPath" :hidden "selection refinement beyond the commands offered")
 (:id "path.fill" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.stroke" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "layer.vectorMask.add" :hidden "vector masks need path editing")
 (:id "layer.vectorMask.fromPath" :hidden "vector masks need path editing")
 (:id "layer.vectorMask.edit" :hidden "vector masks need path editing")
 (:id "layer.vectorMask.moveTo" :hidden "vector masks need path editing")
 (:id "layer.vectorMask.delete" :hidden "vector masks need path editing")
 (:id "layer.rasterize.vectorMask" :hidden "rasterising of vector content")
 (:id "layer.vectorMask.revealAll" :hidden "vector masks need path editing")
 (:id "layer.vectorMask.hideAll" :hidden "vector masks need path editing")
 (:id "layer.vectorMask.currentPath" :hidden "vector masks need path editing")
 (:id "layer.vectorMask.enabled" :hidden "vector masks need path editing")
 (:id "layer.vectorMask.linked" :hidden "vector masks need path editing")
 (:id "layer.rasterize.shape" :hidden "rasterising of vector content")
 (:id "layer.combineShapes.unite" :hidden "shape layers need path editing")
 (:id "layer.combineShapes.subtractFrontShape" :hidden "shape layers need path editing")
 (:id "layer.combineShapes.intersectShapeAreas" :hidden "shape layers need path editing")
 (:id "layer.combineShapes.excludeOverlappingShapes" :hidden "shape layers need path editing")
 (:id "layer.combineShapes.mergeShapeComponents" :hidden "shape layers need path editing")
 (:id "select.convertToShape" :hidden "selection refinement beyond the commands offered")
 (:id "layer.vectorMask.info" :hidden "vector masks need path editing")
 (:id "path.moveAnchors" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.moveHandle" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.bendSegment" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.convertPoint" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.addAnchor" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.deleteAnchor" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.deleteSegment" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.mergeShapeComponents" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.deleteComponents" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.setOperation" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.copyComponents" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "path.pasteComponents" :hidden "vector path editing needs pointer tools that photo mode does not provide")
 (:id "select.refineEdge" :hidden "selection refinement beyond the commands offered")
 (:id "select.focusArea" :hidden "selection refinement beyond the commands offered")
 (:id "paint.setSymmetry" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "paint.transformSymmetry" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "paint.symmetryFromPath" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "paint.symmetryDisable" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "paint.symmetryLastUsed" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "paint.symmetryHide" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "edit.copyMerged" :hidden "edit operation beyond the commands offered")
 (:id "file.newFromClipboard" :hidden "file operation of the desktop app that Emacs does through its own file commands")
 (:id "edit.pasteSpecial.pasteInPlace" :hidden "edit operation beyond the commands offered")
 (:id "edit.transform.again" :hidden "edit operation beyond the commands offered")
 (:id "edit.transform.againCopy" :hidden "edit operation beyond the commands offered")
 (:id "view.newGuide" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "view.moveGuide" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "view.editGuide" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "view.deleteGuide" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "view.clearGuides" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "view.setRulerOrigin" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "view.resetRulerOrigin" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "layer.smartObjects.exportSvg" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.updateVectorSource" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.updateSvg" :hidden "smart object management of the desktop app")
 (:id "edit.assignProfile" :hidden "edit operation beyond the commands offered")
 (:id "edit.convertToProfile" :hidden "edit operation beyond the commands offered")
 (:id "edit.colorSettings" :hidden "edit operation beyond the commands offered")
 (:id "color.profileMismatch" :hidden "colour picker query of the desktop app")
 (:id "edit.profileInfo" :hidden "edit operation beyond the commands offered")
 (:id "view.proofSetup" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "view.proofColors" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "view.gamutWarning" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "brush.mixer.sample" :hidden "brush preset management of the desktop Brushes panel")
 (:id "paint.mixerBrush" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "brush.mixer.load" :hidden "brush preset management of the desktop Brushes panel")
 (:id "brush.mixer.clean" :hidden "brush preset management of the desktop Brushes panel")
 (:id "brush.mixer.autoLoad" :hidden "brush preset management of the desktop Brushes panel")
 (:id "brush.mixer.autoClean" :hidden "brush preset management of the desktop Brushes panel")
 (:id "brush.mixer.sampleAllLayers" :hidden "brush preset management of the desktop Brushes panel")
 (:id "paint.mixerLoad" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "paint.colorReplacement" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "brush.presets.list" :hidden "brush preset management of the desktop Brushes panel")
 (:id "brush.presets.save" :hidden "brush preset management of the desktop Brushes panel")
 (:id "brush.presets.update" :hidden "brush preset management of the desktop Brushes panel")
 (:id "brush.presets.delete" :hidden "brush preset management of the desktop Brushes panel")
 (:id "brush.presets.setCurrent" :hidden "brush preset management of the desktop Brushes panel")
 (:id "brush.defineFromSelection" :hidden "brush preset management of the desktop Brushes panel")
 (:id "brush.get" :hidden "brush preset management of the desktop Brushes panel")
 (:id "brush.presets.rename" :hidden "brush preset management of the desktop Brushes panel")
 (:id "brush.presets.move" :hidden "brush preset management of the desktop Brushes panel")
 (:id "brush.presets.moveGroup" :hidden "brush preset management of the desktop Brushes panel")
 (:id "brush.presets.renameGroup" :hidden "brush preset management of the desktop Brushes panel")
 (:id "brush.presets.deleteGroup" :hidden "brush preset management of the desktop Brushes panel")
 (:id "paint.magicEraser" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "paint.backgroundEraser" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "brush.presets.importAbr" :hidden "brush preset management of the desktop Brushes panel")
 (:id "brush.presets.importImage" :hidden "brush preset management of the desktop Brushes panel")
 (:id "gradient.presets.importGrd" :hidden "gradient preset management of the desktop panel")
 (:id "style.presets.importAsl" :hidden "layer style preset management of the desktop panel")
 (:id "style.presets.exportAsl" :hidden "layer style preset management of the desktop panel")
 (:id "actions.replace" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.load" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.save" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.stopMessage" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.menuItem" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.photoshopStep" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.clearAll" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.reset" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.undoLibrary" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.insertMenuItem" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.insertPath" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.allowToolRecording" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.recordAgain" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.duplicate" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.insert" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.dialog" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.conditional" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.assignSet" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.newSet" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "swatches.list" :hidden "colour swatch management of the desktop Swatches panel")
 (:id "swatches.add" :hidden "colour swatch management of the desktop Swatches panel")
 (:id "swatches.delete" :hidden "colour swatch management of the desktop Swatches panel")
 (:id "swatches.rename" :hidden "colour swatch management of the desktop Swatches panel")
 (:id "swatches.move" :hidden "colour swatch management of the desktop Swatches panel")
 (:id "swatches.moveGroup" :hidden "colour swatch management of the desktop Swatches panel")
 (:id "swatches.newGroup" :hidden "colour swatch management of the desktop Swatches panel")
 (:id "swatches.renameGroup" :hidden "colour swatch management of the desktop Swatches panel")
 (:id "swatches.deleteGroup" :hidden "colour swatch management of the desktop Swatches panel")
 (:id "swatches.use" :hidden "colour swatch management of the desktop Swatches panel")
 (:id "swatches.reset" :hidden "colour swatch management of the desktop Swatches panel")
 (:id "swatches.import" :hidden "colour swatch management of the desktop Swatches panel")
 (:id "swatches.export" :hidden "colour swatch management of the desktop Swatches panel")
 (:id "paint.cloneStamp" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "paint.patternStamp" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "paint.healingBrush" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "paint.spotHealing" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "paint.patch" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "paint.contentAwareMove" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "paint.remove" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "paint.dodge" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "paint.burn" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "paint.sponge" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "paint.blur" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "paint.sharpen" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "paint.smudge" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "paint.historyBrush" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "paint.artHistoryBrush" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "paint.adjustmentBrush" :hidden "painting tool driven by the pointer; use the engine runner for its parameters")
 (:id "image.duplicate" :hidden "image operation beyond the commands offered")
 (:id "image.perspectiveCrop" :hidden "image operation beyond the commands offered")
 (:id "select.magneticLasso" :hidden "selection refinement beyond the commands offered")
 (:id "select.isolateLayers" :hidden "selection refinement beyond the commands offered")
 (:id "select.transformSelection" :hidden "selection refinement beyond the commands offered")
 (:id "edit.pasteSpecial.pasteInto" :hidden "edit operation beyond the commands offered")
 (:id "edit.pasteSpecial.pasteOutside" :hidden "edit operation beyond the commands offered")
 (:id "image.revealAll" :hidden "image operation beyond the commands offered")
 (:id "layer.layerStyle.copyLayerStyle" :hidden "layer style management beyond the common effects")
 (:id "layer.layerStyle.pasteLayerStyle" :hidden "layer style management beyond the common effects")
 (:id "layer.layerStyle.hideAllEffects" :hidden "layer style management beyond the common effects")
 (:id "layer.layerStyle.showAllEffects" :hidden "layer style management beyond the common effects")
 (:id "layer.layerMask.enabled" :hidden "layer operation beyond the panel commands")
 (:id "layer.layerMask.linked" :hidden "layer operation beyond the panel commands")
 (:id "layer.rasterize.allLayers" :hidden "rasterising of vector content")
 (:id "layer.rasterize.type" :hidden "rasterising of vector content")
 (:id "layer.rasterize.fillContent" :hidden "rasterising of vector content")
 (:id "layer.rasterize.smartObject" :hidden "rasterising of vector content")
 (:id "layer.delete.hiddenLayers" :hidden "layer operation beyond the panel commands")
 (:id "layer.toggleLockTransparency" :hidden "layer operation beyond the panel commands")
 (:id "file.closeAll" :hidden "file operation of the desktop app that Emacs does through its own file commands")
 (:id "file.closeOthers" :hidden "file operation of the desktop app that Emacs does through its own file commands")
 (:id "file.revealInFinder" :hidden "file operation of the desktop app that Emacs does through its own file commands")
 (:id "file.openAsSmartObject" :hidden "file operation of the desktop app that Emacs does through its own file commands")
 (:id "file.approveMemory" :hidden "file operation of the desktop app that Emacs does through its own file commands")
 (:id "file.automate.conditionalModeChange" :hidden "batch automation of the desktop app")
 (:id "file.automate.batch" :hidden "batch automation of the desktop app")
 (:id "file.scripts.imageProcessor" :hidden "scripts of the desktop app")
 (:id "file.rawSaveImages" :hidden "file operation of the desktop app that Emacs does through its own file commands")
 (:id "file.scripts.loadFilesIntoStack" :hidden "scripts of the desktop app")
 (:id "file.scripts.loadMultipleDicomFiles" :hidden "scripts of the desktop app")
 (:id "file.export.colorLookupTables" :hidden "export dialogs of the desktop app; Emacs exports through ui.export")
 (:id "view.newGuideLayout" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "view.newGuidesFromShape" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "view.clearCanvasGuides" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "file.exrParts" :hidden "file operation of the desktop app that Emacs does through its own file commands")
 (:id "file.openExrParts" :hidden "file operation of the desktop app that Emacs does through its own file commands")
 (:id "type.antiAlias.none" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.antiAlias.sharp" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.antiAlias.crisp" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.antiAlias.strong" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.antiAlias.smooth" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.antiAlias.windowsLcd" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.antiAlias.windows" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.orientation.horizontal" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.orientation.vertical" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.standardLigatures" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.contextualAlternates" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.discretionaryLigatures" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.swash" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.oldstyle" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.stylisticAlternates" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.titlingAlternates" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.ornaments" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.ordinals" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.fractions" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.numerals.default" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.numerals.lining" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.numerals.oldstyle" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.numerals.proportional" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.numerals.tabular" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.numerals.proportionalLining" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.numerals.tabularLining" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.numerals.proportionalOldstyle" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.numerals.tabularOldstyle" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.createWorkPath" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.convertToShape" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.rasterizeTypeLayer" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.convertToParagraphText" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.convertToPointText" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.warpText" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.attachToPath" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.setPathPlacement" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.detachFromPath" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.updateAllTextLayers" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.replaceAllMissingFonts" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.resolveMissingFonts" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.pasteLoremIpsum" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.saveDefaultTypeStyles" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.loadDefaultTypeStyles" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.resetCharacter" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.stylisticSets.set1" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.stylisticSets.set2" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.stylisticSets.set3" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.stylisticSets.set4" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.stylisticSets.set5" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.stylisticSets.set6" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.stylisticSets.set7" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.stylisticSets.set8" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.stylisticSets.set9" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.stylisticSets.set10" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.stylisticSets.set11" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.stylisticSets.set12" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.stylisticSets.set13" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.stylisticSets.set14" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.stylisticSets.set15" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.stylisticSets.set16" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.stylisticSets.set17" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.stylisticSets.set18" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.stylisticSets.set19" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.openType.stylisticSets.set20" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.fillPath" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.characterStyle.new" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.characterStyle.duplicate" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.characterStyle.delete" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.characterStyle.rename" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.characterStyle.set" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.characterStyle.apply" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.characterStyle.redefine" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.characterStyle.clearOverride" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.characterStyle.list" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.paragraphStyle.new" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.paragraphStyle.duplicate" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.paragraphStyle.delete" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.paragraphStyle.rename" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.paragraphStyle.set" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.paragraphStyle.apply" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.paragraphStyle.redefine" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.paragraphStyle.clearOverride" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.paragraphStyle.list" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "edit.checkSpelling" :hidden "edit operation beyond the commands offered")
 (:id "type.insertText" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.hitTest" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.caret" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.navigate" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "filter.convertForSmartFilters" :hidden "filter beyond the common ones offered")
 (:id "layer.smartObjects.newSmartObjectViaCopy" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.editContents" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.resetTransform" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.saveContents" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.replaceContents" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.exportContents" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.relinkToFile" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.updateModifiedContent" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.updateChanged" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.updateAllModifiedContent" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.convertToLayers" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.convertToEmbedded" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.embedAllLinked" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.convertToLinked" :hidden "smart object management of the desktop app")
 (:id "layer.smartFilter.disableSmartFilters" :hidden "smart filter management of the desktop app")
 (:id "layer.smartFilter.deleteFilterMask" :hidden "smart filter management of the desktop app")
 (:id "layer.smartFilter.disableFilterMask" :hidden "smart filter management of the desktop app")
 (:id "layer.smartFilter.blendingOptions" :hidden "smart filter management of the desktop app")
 (:id "layer.smartFilter.clearSmartFilters" :hidden "smart filter management of the desktop app")
 (:id "layer.smartFilter.setVisible" :hidden "smart filter management of the desktop app")
 (:id "layer.smartFilter.setParams" :hidden "smart filter management of the desktop app")
 (:id "layer.smartFilter.delete" :hidden "smart filter management of the desktop app")
 (:id "layer.smartFilter.move" :hidden "smart filter management of the desktop app")
 (:id "layer.smartFilter.transfer" :hidden "smart filter management of the desktop app")
 (:id "select.findLayers" :hidden "selection refinement beyond the commands offered")
 (:id "layer.selectLinkedLayers" :hidden "layer operation beyond the panel commands")
 (:id "layer.distribute.topEdges" :hidden "distributing needs several selected layers; use the engine runner")
 (:id "layer.distribute.verticalCenters" :hidden "distributing needs several selected layers; use the engine runner")
 (:id "layer.distribute.bottomEdges" :hidden "distributing needs several selected layers; use the engine runner")
 (:id "layer.distribute.leftEdges" :hidden "distributing needs several selected layers; use the engine runner")
 (:id "layer.distribute.horizontalCenters" :hidden "distributing needs several selected layers; use the engine runner")
 (:id "layer.distribute.rightEdges" :hidden "distributing needs several selected layers; use the engine runner")
 (:id "layer.distribute.horizontally" :hidden "distributing needs several selected layers; use the engine runner")
 (:id "layer.distribute.vertically" :hidden "distributing needs several selected layers; use the engine runner")
 (:id "layer.linkLayers" :hidden "layer operation beyond the panel commands")
 (:id "layer.copyToDocument" :hidden "layer operation beyond the panel commands")
 (:id "prefs.get" :hidden "preferences of the desktop app")
 (:id "prefs.set" :hidden "preferences of the desktop app")
 (:id "prefs.reset" :hidden "preferences of the desktop app")
 (:id "prefs.resetWarningDialogs" :hidden "preferences of the desktop app")
 (:id "edit.preferences.general" :hidden "preferences of the desktop app")
 (:id "edit.preferences.interface" :hidden "preferences of the desktop app")
 (:id "edit.preferences.workspace" :hidden "preferences of the desktop app")
 (:id "edit.preferences.tools" :hidden "preferences of the desktop app")
 (:id "edit.preferences.historyLog" :hidden "preferences of the desktop app")
 (:id "edit.preferences.fileHandling" :hidden "preferences of the desktop app")
 (:id "edit.preferences.export" :hidden "preferences of the desktop app")
 (:id "edit.preferences.performance" :hidden "preferences of the desktop app")
 (:id "edit.preferences.scratchDisks" :hidden "preferences of the desktop app")
 (:id "edit.preferences.cursors" :hidden "preferences of the desktop app")
 (:id "edit.preferences.transparencyAndGamut" :hidden "preferences of the desktop app")
 (:id "edit.preferences.unitsAndRulers" :hidden "preferences of the desktop app")
 (:id "edit.preferences.guidesGridAndSlices" :hidden "preferences of the desktop app")
 (:id "edit.preferences.plugIns" :hidden "preferences of the desktop app")
 (:id "edit.preferences.type" :hidden "preferences of the desktop app")
 (:id "edit.preferences.enhancedControls" :hidden "preferences of the desktop app")
 (:id "edit.preferences.rawDefaults" :hidden "preferences of the desktop app")
 (:id "edit.preferences.integrations" :hidden "preferences of the desktop app")
 (:id "edit.keyboardShortcuts" :hidden "edit operation beyond the commands offered")
 (:id "edit.menus" :hidden "edit operation beyond the commands offered")
 (:id "edit.customizeSaveFormats" :hidden "edit operation beyond the commands offered")
 (:id "edit.toolbar" :hidden "edit operation beyond the commands offered")
 (:id "edit.purge.undo" :hidden "edit operation beyond the commands offered")
 (:id "edit.purge.clipboard" :hidden "edit operation beyond the commands offered")
 (:id "edit.purge.histories" :hidden "edit operation beyond the commands offered")
 (:id "edit.purge.videoCache" :hidden "edit operation beyond the commands offered")
 (:id "edit.purge.all" :hidden "edit operation beyond the commands offered")
 (:id "edit.defineBrushPreset" :hidden "edit operation beyond the commands offered")
 (:id "edit.defineCustomShape" :hidden "edit operation beyond the commands offered")
 (:id "edit.findAndReplaceText" :hidden "edit operation beyond the commands offered")
 (:id "edit.presets.presetManager" :hidden "preset manager of the desktop app")
 (:id "edit.presets.exportImportPresets" :hidden "preset manager of the desktop app")
 (:id "edit.fillForegroundPreserve" :hidden "edit operation beyond the commands offered")
 (:id "edit.fillBackgroundPreserve" :hidden "edit operation beyond the commands offered")
 (:id "edit.fillHistory" :hidden "edit operation beyond the commands offered")
 (:id "image.detectFaces" :hidden "image operation beyond the commands offered")
 (:id "view.colorSamplers.add" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "view.colorSamplers.move" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "view.colorSamplers.delete" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "view.colorSamplers.clear" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "view.colorSamplers.list" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "tools.decreaseBrushHardness" :hidden "tool option of the desktop options bar")
 (:id "tools.increaseBrushHardness" :hidden "tool option of the desktop options bar")
 (:id "tools.previousBrush" :hidden "tool option of the desktop options bar")
 (:id "tools.nextBrush" :hidden "tool option of the desktop options bar")
 (:id "tools.firstBrush" :hidden "tool option of the desktop options bar")
 (:id "tools.lastBrush" :hidden "tool option of the desktop options bar")
 (:id "tools.rotateBrush" :hidden "tool option of the desktop options bar")
 (:id "layer.stampDown" :hidden "layer operation beyond the panel commands")
 (:id "edit.autoAlignLayers" :hidden "edit operation beyond the commands offered")
 (:id "edit.autoBlendLayers" :hidden "edit operation beyond the commands offered")
 (:id "file.automate.photomerge" :hidden "batch automation of the desktop app")
 (:id "file.automate.mergeToHdrPro" :hidden "batch automation of the desktop app")
 (:id "file.automate.cropAndStraightenPhotos" :hidden "batch automation of the desktop app")
 (:id "filter.lensCorrection" :hidden "filter beyond the common ones offered")
 (:id "filter.adaptiveWideAngle" :hidden "filter beyond the common ones offered")
 (:id "filter.cameraRaw" :hidden "filter beyond the common ones offered")
 (:id "file.automate.lensCorrection" :hidden "batch automation of the desktop app")
 (:id "filter.vanishingPoint" :hidden "filter beyond the common ones offered")
 (:id "image.applyImage" :hidden "image operation beyond the commands offered")
 (:id "image.calculations" :hidden "image operation beyond the commands offered")
 (:id "channel.new" :hidden "the Channels panel of the desktop app")
 (:id "channel.newSpot" :hidden "the Channels panel of the desktop app")
 (:id "channel.duplicate" :hidden "the Channels panel of the desktop app")
 (:id "channel.delete" :hidden "the Channels panel of the desktop app")
 (:id "channel.rename" :hidden "the Channels panel of the desktop app")
 (:id "channel.move" :hidden "the Channels panel of the desktop app")
 (:id "channel.target" :hidden "the Channels panel of the desktop app")
 (:id "channel.setVisible" :hidden "the Channels panel of the desktop app")
 (:id "channel.options" :hidden "the Channels panel of the desktop app")
 (:id "channel.mergeSpot" :hidden "the Channels panel of the desktop app")
 (:id "channel.split" :hidden "the Channels panel of the desktop app")
 (:id "channel.merge" :hidden "the Channels panel of the desktop app")
 (:id "channel.list" :hidden "the Channels panel of the desktop app")
 (:id "channel.target.composite" :hidden "the Channels panel of the desktop app")
 (:id "channel.target.layerMask" :hidden "the Channels panel of the desktop app")
 (:id "select.loadLuminosity" :hidden "selection refinement beyond the commands offered")
 (:id "channel.target.slot3" :hidden "the Channels panel of the desktop app")
 (:id "channel.target.slot4" :hidden "the Channels panel of the desktop app")
 (:id "channel.target.slot5" :hidden "the Channels panel of the desktop app")
 (:id "channel.target.slot6" :hidden "the Channels panel of the desktop app")
 (:id "channel.target.slot7" :hidden "the Channels panel of the desktop app")
 (:id "channel.target.slot8" :hidden "the Channels panel of the desktop app")
 (:id "channel.target.slot9" :hidden "the Channels panel of the desktop app")
 (:id "channel.target.slot10" :hidden "the Channels panel of the desktop app")
 (:id "channel.target.slot11" :hidden "the Channels panel of the desktop app")
 (:id "channel.load.slot3" :hidden "the Channels panel of the desktop app")
 (:id "channel.load.slot4" :hidden "the Channels panel of the desktop app")
 (:id "channel.load.slot5" :hidden "the Channels panel of the desktop app")
 (:id "channel.load.slot6" :hidden "the Channels panel of the desktop app")
 (:id "channel.load.slot7" :hidden "the Channels panel of the desktop app")
 (:id "channel.load.slot8" :hidden "the Channels panel of the desktop app")
 (:id "channel.load.slot9" :hidden "the Channels panel of the desktop app")
 (:id "channel.load.slot10" :hidden "the Channels panel of the desktop app")
 (:id "channel.load.slot11" :hidden "the Channels panel of the desktop app")
 (:id "image.adjustments.blackWhite.auto" :hidden "image operation beyond the commands offered")
 (:id "image.adjustments.colorLookup.list" :hidden "image operation beyond the commands offered")
 (:id "layer.layerMask.fromTransparency" :hidden "layer operation beyond the panel commands")
 (:id "layer.maskAllObjects" :hidden "layer operation beyond the panel commands")
 (:id "layer.matting.removeBlackMatte" :hidden "matting of the desktop app")
 (:id "layer.matting.removeWhiteMatte" :hidden "matting of the desktop app")
 (:id "layer.matting.colorDecontaminate" :hidden "matting of the desktop app")
 (:id "layer.smartObjects.stackMode.entropy" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.stackMode.kurtosis" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.stackMode.maximum" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.stackMode.mean" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.stackMode.median" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.stackMode.minimum" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.stackMode.range" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.stackMode.skewness" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.stackMode.standardDeviation" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.stackMode.summation" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.stackMode.variance" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.stackMode.none" :hidden "smart object management of the desktop app")
 (:id "layer.smartObjects.revealInFinder" :hidden "smart object management of the desktop app")
 (:id "layer.layerStyle.blendingOptions" :hidden "layer style management beyond the common effects")
 (:id "layer.layerStyle.globalLight" :hidden "layer style management beyond the common effects")
 (:id "layer.layerStyle.createLayer" :hidden "layer style management beyond the common effects")
 (:id "layer.layerStyle.scaleEffects" :hidden "layer style management beyond the common effects")
 (:id "layer.layerStyle.transferEffects" :hidden "layer style management beyond the common effects")
 (:id "layer.layerContentOptions" :hidden "layer operation beyond the panel commands")
 (:id "layer.quickExportAsPng" :hidden "layer operation beyond the panel commands")
 (:id "layer.exportAs" :hidden "layer operation beyond the panel commands")
 (:id "layer.copyCSS" :hidden "layer operation beyond the panel commands")
 (:id "layer.copySvg" :hidden "layer operation beyond the panel commands")
 (:id "layer.copyShapeAttributes" :hidden "layer operation beyond the panel commands")
 (:id "layer.pasteShapeAttributes" :hidden "layer operation beyond the panel commands")
 (:id "layer.xmpMetadata" :hidden "layer operation beyond the panel commands")
 (:id "image.mode.indexedColor" :hidden "image operation beyond the commands offered")
 (:id "image.mode.colorTable" :hidden "image operation beyond the commands offered")
 (:id "image.mode.bitmap" :hidden "image operation beyond the commands offered")
 (:id "image.mode.duotone" :hidden "image operation beyond the commands offered")
 (:id "image.mode.multichannel" :hidden "image operation beyond the commands offered")
 (:id "edit.definePattern" :hidden "edit operation beyond the commands offered")
 (:id "pattern.list" :hidden "pattern preset management of the desktop panel")
 (:id "pattern.rename" :hidden "pattern preset management of the desktop panel")
 (:id "pattern.delete" :hidden "pattern preset management of the desktop panel")
 (:id "pattern.import" :hidden "pattern preset management of the desktop panel")
 (:id "pattern.export" :hidden "pattern preset management of the desktop panel")
 (:id "layer.newFillLayer.pattern" :hidden "layer operation beyond the panel commands")
 (:id "brush.texturePattern" :hidden "brush preset management of the desktop Brushes panel")
 (:id "edit.transform.warp" :hidden "edit operation beyond the commands offered")
 (:id "layer.smartObjects.warp" :hidden "smart object management of the desktop app")
 (:id "edit.transform.splitWarpCrosswise" :hidden "edit operation beyond the commands offered")
 (:id "edit.transform.splitWarpHorizontally" :hidden "edit operation beyond the commands offered")
 (:id "edit.transform.splitWarpVertically" :hidden "edit operation beyond the commands offered")
 (:id "edit.transform.removeWarpSplit" :hidden "edit operation beyond the commands offered")
 (:id "edit.transform.warpGrid" :hidden "edit operation beyond the commands offered")
 (:id "layerComp.new" :hidden "the Layer Comps panel of the desktop app")
 (:id "layerComp.update" :hidden "the Layer Comps panel of the desktop app")
 (:id "layerComp.apply" :hidden "the Layer Comps panel of the desktop app")
 (:id "layerComp.previous" :hidden "the Layer Comps panel of the desktop app")
 (:id "layerComp.next" :hidden "the Layer Comps panel of the desktop app")
 (:id "layerComp.delete" :hidden "the Layer Comps panel of the desktop app")
 (:id "layerComp.reorder" :hidden "the Layer Comps panel of the desktop app")
 (:id "layerComp.duplicate" :hidden "the Layer Comps panel of the desktop app")
 (:id "layerComp.rename" :hidden "the Layer Comps panel of the desktop app")
 (:id "layerComp.setComment" :hidden "the Layer Comps panel of the desktop app")
 (:id "layerComp.setOptions" :hidden "the Layer Comps panel of the desktop app")
 (:id "layerComp.restoreLastDocumentState" :hidden "the Layer Comps panel of the desktop app")
 (:id "layerComp.updateWarnings" :hidden "the Layer Comps panel of the desktop app")
 (:id "layerComp.list" :hidden "the Layer Comps panel of the desktop app")
 (:id "layer.new.artboard" :hidden "rare new-layer variants")
 (:id "layer.new.artboardFromGroup" :hidden "rare new-layer variants")
 (:id "layer.new.artboardFromLayers" :hidden "rare new-layer variants")
 (:id "layer.artboard.set" :hidden "artboards of the desktop app")
 (:id "view.clearSelectedArtboardGuides" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "layer.artboard.addBeside" :hidden "artboards of the desktop app")
 (:id "view.show.artboardNames" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "file.export.artboardsToFiles" :hidden "export dialogs of the desktop app; Emacs exports through ui.export")
 (:id "file.export.artboardsToPdf" :hidden "export dialogs of the desktop app; Emacs exports through ui.export")
 (:id "filter.liquify" :hidden "filter beyond the common ones offered")
 (:id "edit.puppetWarp" :hidden "edit operation beyond the commands offered")
 (:id "layer.smartObjects.puppetWarp" :hidden "smart object management of the desktop app")
 (:id "edit.perspectiveWarp" :hidden "edit operation beyond the commands offered")
 (:id "layer.smartObjects.perspectiveWarp" :hidden "smart object management of the desktop app")
 (:id "image.analysis.setMeasurementScale" :hidden "analysis tools of the desktop app")
 (:id "image.analysis.selectDataPoints" :hidden "analysis tools of the desktop app")
 (:id "image.analysis.recordMeasurements" :hidden "analysis tools of the desktop app")
 (:id "image.analysis.rulerTool" :hidden "analysis tools of the desktop app")
 (:id "image.analysis.countTool" :hidden "analysis tools of the desktop app")
 (:id "image.analysis.placeScaleMarker" :hidden "analysis tools of the desktop app")
 (:id "image.analysis.straightenLayer" :hidden "analysis tools of the desktop app")
 (:id "image.analysis.info" :hidden "analysis tools of the desktop app")
 (:id "count.add" :hidden "the Count tool of the desktop app")
 (:id "count.remove" :hidden "the Count tool of the desktop app")
 (:id "count.move" :hidden "the Count tool of the desktop app")
 (:id "count.clear" :hidden "the Count tool of the desktop app")
 (:id "count.newGroup" :hidden "the Count tool of the desktop app")
 (:id "count.deleteGroup" :hidden "the Count tool of the desktop app")
 (:id "count.setGroup" :hidden "the Count tool of the desktop app")
 (:id "measurementLog.list" :hidden "the Measurement Log panel of the desktop app")
 (:id "measurementLog.delete" :hidden "the Measurement Log panel of the desktop app")
 (:id "measurementLog.export" :hidden "the Measurement Log panel of the desktop app")
 (:id "notes.add" :hidden "notes of the desktop app")
 (:id "notes.set" :hidden "notes of the desktop app")
 (:id "notes.delete" :hidden "notes of the desktop app")
 (:id "notes.list" :hidden "notes of the desktop app")
 (:id "file.import.notes" :hidden "imports of the desktop app")
 (:id "type.font.favorite" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "type.font.library" :hidden "text layers need a text editing surface that photo mode does not provide")
 (:id "history.undo" :hidden "history panel management of the desktop app")
 (:id "history.redo" :hidden "history panel management of the desktop app")
 (:id "history.deleteState" :hidden "history panel management of the desktop app")
 (:id "history.newDocument" :hidden "history panel management of the desktop app")
 (:id "history.renameSnapshot" :hidden "history panel management of the desktop app")
 (:id "history.deleteSnapshot" :hidden "history panel management of the desktop app")
 (:id "history.options" :hidden "history panel management of the desktop app")
 (:id "history.setSource" :hidden "history panel management of the desktop app")
 (:id "view.proofSetup.workingCyanPlate" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "view.proofSetup.workingMagentaPlate" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "view.proofSetup.workingYellowPlate" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "view.proofSetup.workingBlackPlate" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "view.proofSetup.workingCmyPlate" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "view.proofSetup.legacyMacintoshRgb" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "view.proofSetup.colorBlindnessProtanopia" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "view.proofSetup.colorBlindnessDeuteranopia" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "view.thirtyTwoBitPreviewOptions" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "gradient.presets.list" :hidden "gradient preset management of the desktop panel")
 (:id "gradient.presets.select" :hidden "gradient preset management of the desktop panel")
 (:id "gradient.presets.stop" :hidden "gradient preset management of the desktop panel")
 (:id "gradient.presets.apply" :hidden "gradient preset management of the desktop panel")
 (:id "gradient.presets.new" :hidden "gradient preset management of the desktop panel")
 (:id "gradient.presets.edit" :hidden "gradient preset management of the desktop panel")
 (:id "gradient.presets.reset" :hidden "gradient preset management of the desktop panel")
 (:id "pattern.presets.list" :hidden "pattern preset management of the desktop panel")
 (:id "pattern.presets.select" :hidden "pattern preset management of the desktop panel")
 (:id "pattern.presets.apply" :hidden "pattern preset management of the desktop panel")
 (:id "pattern.presets.new" :hidden "pattern preset management of the desktop panel")
 (:id "pattern.presets.edit" :hidden "pattern preset management of the desktop panel")
 (:id "style.presets.list" :hidden "layer style preset management of the desktop panel")
 (:id "style.presets.apply" :hidden "layer style preset management of the desktop panel")
 (:id "style.presets.new" :hidden "layer style preset management of the desktop panel")
 (:id "style.presets.edit" :hidden "layer style preset management of the desktop panel")
 (:id "style.presets.reset" :hidden "layer style preset management of the desktop panel")
 (:id "shape.presets.importCsh" :hidden "vector shape drawing needs pointer tools that photo mode does not provide")
 (:id "shape.presets.list" :hidden "vector shape drawing needs pointer tools that photo mode does not provide")
 (:id "shape.presets.place" :hidden "vector shape drawing needs pointer tools that photo mode does not provide")
 (:id "shape.presets.new" :hidden "vector shape drawing needs pointer tools that photo mode does not provide")
 (:id "shape.presets.edit" :hidden "vector shape drawing needs pointer tools that photo mode does not provide")
 (:id "shape.presets.reset" :hidden "vector shape drawing needs pointer tools that photo mode does not provide")
 (:id "tool.presets.list" :hidden "tool option presets of the desktop options bar")
 (:id "tool.presets.new" :hidden "tool option presets of the desktop options bar")
 (:id "tool.presets.select" :hidden "tool option presets of the desktop options bar")
 (:id "tool.presets.edit" :hidden "tool option presets of the desktop options bar")
 (:id "tool.presets.reset" :hidden "tool option presets of the desktop options bar")
 (:id "tool.presets.sortByTool" :hidden "tool option presets of the desktop options bar")
 (:id "tool.presets.convertAll" :hidden "tool option presets of the desktop options bar")
 (:id "cloneSource.list" :hidden "the Clone Source panel of the desktop app")
 (:id "cloneSource.select" :hidden "the Clone Source panel of the desktop app")
 (:id "cloneSource.set" :hidden "the Clone Source panel of the desktop app")
 (:id "cloneSource.resetTransform" :hidden "the Clone Source panel of the desktop app")
 (:id "cloneSource.overlay" :hidden "the Clone Source panel of the desktop app")
 (:id "document.presets.list" :hidden "document management of the desktop app")
 (:id "document.presets.get" :hidden "document management of the desktop app")
 (:id "document.presets.save" :hidden "document management of the desktop app")
 (:id "document.presets.delete" :hidden "document management of the desktop app")
 (:id "document.presets.rename" :hidden "document management of the desktop app")
 (:id "document.recent.list" :hidden "document management of the desktop app")
 (:id "document.recent.add" :hidden "document management of the desktop app")
 (:id "file.export.presets.list" :hidden "export dialogs of the desktop app; Emacs exports through ui.export")
 (:id "file.export.presets.get" :hidden "export dialogs of the desktop app; Emacs exports through ui.export")
 (:id "file.export.presets.save" :hidden "export dialogs of the desktop app; Emacs exports through ui.export")
 (:id "file.export.presets.delete" :hidden "export dialogs of the desktop app; Emacs exports through ui.export")
 (:id "file.export.presets.rename" :hidden "export dialogs of the desktop app; Emacs exports through ui.export")
 (:id "filter.render.flame" :hidden "filter beyond the common ones offered")
 (:id "filter.render.pictureFrame" :hidden "filter beyond the common ones offered")
 (:id "filter.render.tree" :hidden "filter beyond the common ones offered")
 (:id "slice.new" :hidden "slices belong to web export of the desktop app")
 (:id "slice.fromGuides" :hidden "slices belong to web export of the desktop app")
 (:id "slice.set" :hidden "slices belong to web export of the desktop app")
 (:id "slice.promote" :hidden "slices belong to web export of the desktop app")
 (:id "slice.delete" :hidden "slices belong to web export of the desktop app")
 (:id "slice.divide" :hidden "slices belong to web export of the desktop app")
 (:id "slice.list" :hidden "slices belong to web export of the desktop app")
 (:id "layer.newLayerBasedSlice" :hidden "layer operation beyond the panel commands")
 (:id "view.lockSlices" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "view.clearSlices" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "file.export.saveForWebLegacy" :hidden "export dialogs of the desktop app; Emacs exports through ui.export")
 (:id "file.export.exportPreferences" :hidden "export dialogs of the desktop app; Emacs exports through ui.export")
 (:id "file.export.share" :hidden "export dialogs of the desktop app; Emacs exports through ui.export")
 (:id "file.generate.imageAssets" :hidden "file operation of the desktop app that Emacs does through its own file commands")
 (:id "file.automate.contactSheetII" :hidden "batch automation of the desktop app")
 (:id "file.automate.createDroplet" :hidden "batch automation of the desktop app")
 (:id "file.automate.runDroplet" :hidden "batch automation of the desktop app")
 (:id "file.scripts.statistics" :hidden "scripts of the desktop app")
 (:id "file.scripts.browse" :hidden "scripts of the desktop app")
 (:id "file.scripts.scriptEventsManager" :hidden "scripts of the desktop app")
 (:id "file.print" :hidden "file operation of the desktop app that Emacs does through its own file commands")
 (:id "file.print.printers" :hidden "file operation of the desktop app that Emacs does through its own file commands")
 (:id "file.print.page" :hidden "file operation of the desktop app that Emacs does through its own file commands")
 (:id "file.printers" :hidden "file operation of the desktop app that Emacs does through its own file commands")
 (:id "file.printOneCopy" :hidden "file operation of the desktop app that Emacs does through its own file commands")
 (:id "file.package" :hidden "file operation of the desktop app that Emacs does through its own file commands")
 (:id "file.export.pathsToIllustrator" :hidden "export dialogs of the desktop app; Emacs exports through ui.export")
 (:id "edit.installedProfiles" :hidden "edit operation beyond the commands offered")
 (:id "edit.importProfile" :hidden "edit operation beyond the commands offered")
 (:id "layer.selectInRect" :hidden "layer operation beyond the panel commands")
 (:id "move.showPreviousLayerBoundary" :hidden "pointer tool primitive; the Move tool maps drags to layer.translate")
 (:id "move.showNextLayerBoundary" :hidden "pointer tool primitive; the Move tool maps drags to layer.translate")
 (:id "layer.pickAt" :hidden "layer operation beyond the panel commands")
 (:id "layer.addAboveToSelection" :hidden "layer operation beyond the panel commands")
 (:id "layer.addBelowToSelection" :hidden "layer operation beyond the panel commands")
 (:id "layer.new.frame" :hidden "rare new-layer variants")
 (:id "layer.new.frameFromLayers" :hidden "rare new-layer variants")
 (:id "layer.frame.set" :hidden "frames of the desktop app")
 (:id "layer.frame.info" :hidden "frames of the desktop app")
 (:id "layer.frame.convert" :hidden "frames of the desktop app")
 (:id "layer.frame.setContent" :hidden "frames of the desktop app")
 (:id "layer.frame.fit" :hidden "frames of the desktop app")
 (:id "edit.presets.migratePresets" :hidden "preset manager of the desktop app")
 (:id "image.trap" :hidden "image operation beyond the commands offered")
 (:id "timeline.create" :hidden "the Timeline panel of video and animation documents")
 (:id "timeline.delete" :hidden "the Timeline panel of video and animation documents")
 (:id "timeline.setFrame" :hidden "the Timeline panel of video and animation documents")
 (:id "timeline.nextFrame" :hidden "the Timeline panel of video and animation documents")
 (:id "timeline.previousFrame" :hidden "the Timeline panel of video and animation documents")
 (:id "timeline.setProps" :hidden "the Timeline panel of video and animation documents")
 (:id "timeline.info" :hidden "the Timeline panel of video and animation documents")
 (:id "layer.videoLayers.newBlankVideoLayer" :hidden "video layers of the desktop app")
 (:id "layer.videoLayers.insertBlankFrame" :hidden "video layers of the desktop app")
 (:id "layer.videoLayers.duplicateFrame" :hidden "video layers of the desktop app")
 (:id "layer.videoLayers.deleteFrame" :hidden "video layers of the desktop app")
 (:id "layer.videoLayers.restoreFrame" :hidden "video layers of the desktop app")
 (:id "layer.videoLayers.restoreAllFrames" :hidden "video layers of the desktop app")
 (:id "layer.videoLayers.showAlteredVideo" :hidden "video layers of the desktop app")
 (:id "layer.videoLayers.rasterize" :hidden "video layers of the desktop app")
 (:id "layer.rasterize.video" :hidden "rasterising of vector content")
 (:id "layer.videoLayers.newVideoLayerFromFile" :hidden "video layers of the desktop app")
 (:id "layer.videoLayers.replaceFootage" :hidden "video layers of the desktop app")
 (:id "layer.videoLayers.interpretFootage" :hidden "video layers of the desktop app")
 (:id "layer.videoLayers.reloadFrame" :hidden "video layers of the desktop app")
 (:id "file.import.videoFramesToLayers" :hidden "imports of the desktop app")
 (:id "file.export.renderVideo" :hidden "export dialogs of the desktop app; Emacs exports through ui.export")
 (:id "jobs.list" :hidden "background job control of the engine host")
 (:id "jobs.cancel" :hidden "background job control of the engine host")
 (:id "file.import.wiaSupport" :hidden "imports of the desktop app")
 (:id "layer.rasterize.layerStyle" :hidden "rasterising of vector content")
 (:id "image.variables.define" :hidden "image operation beyond the commands offered")
 (:id "image.variables.dataSets" :hidden "image operation beyond the commands offered")
 (:id "image.applyDataSet" :hidden "image operation beyond the commands offered")
 (:id "file.import.variableDataSets" :hidden "imports of the desktop app")
 (:id "file.export.dataSetsAsFiles" :hidden "export dialogs of the desktop app; Emacs exports through ui.export")
 (:id "variables.list" :hidden "data-driven graphics of the desktop app")
 (:id "plugin.list" :hidden "plug-in hosting of the desktop app")
 (:id "plugin.install" :hidden "plug-in hosting of the desktop app")
 (:id "plugin.remove" :hidden "plug-in hosting of the desktop app")
 (:id "plugin.reload" :hidden "plug-in hosting of the desktop app")
 (:id "plugin.run" :hidden "plug-in hosting of the desktop app")
 (:id "layer.setExpanded" :hidden "layer operation beyond the panel commands")
 (:id "layer.setEffectsExpanded" :hidden "layer operation beyond the panel commands")
 (:id "layer.setEffectsVisible" :hidden "layer operation beyond the panel commands")
 (:id "view.layerMask" :hidden "view state of the desktop app (guides, proofs, rulers, samplers)")
 (:id "layer.toggleMaskOverlay" :hidden "layer operation beyond the panel commands")
 (:id "layer.layerMask.edit" :hidden "layer operation beyond the panel commands")
 (:id "actions.setHistory" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.setPlayback" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.move" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.list" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.get" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.record" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.stop" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.play" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.delete" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.toggle" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.rename" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "actions.setColor" :hidden "the Actions panel records and replays steps of the desktop app")
 (:id "curves.presets.list" :hidden "curve presets of the desktop dialog")
 (:id "curves.presets.save" :hidden "curve presets of the desktop dialog")
 (:id "curves.presets.load" :hidden "curve presets of the desktop dialog")
 (:id "curves.presets.delete" :hidden "curve presets of the desktop dialog")
)
