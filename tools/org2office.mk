# Pattern rules that build office files from Org files, rebuilding only
# what is stale.  Include it from a project Makefile, or run it directly:
#
#   make -f /path/to/tools/org2office.mk report.docx slides.pptx
#
# ORG2OFFICE names the script (default: org2office next to this file).
ORG2OFFICE ?= $(dir $(lastword $(MAKEFILE_LIST)))org2office

%.docx: %.org
	$(ORG2OFFICE) -f docx $<
%.pdf: %.org
	$(ORG2OFFICE) -f pdf $<
%.pptx: %.org
	$(ORG2OFFICE) -f pptx $<
%.xlsx: %.org
	$(ORG2OFFICE) -f xlsx $<
%.epub: %.org
	$(ORG2OFFICE) -f epub $<
%.hwpx: %.org
	$(ORG2OFFICE) -f hwpx $<
%.hwp: %.org
	$(ORG2OFFICE) -f hwp $<
%.docm: %.org
	$(ORG2OFFICE) -f docm $<
%.dotx: %.org
	$(ORG2OFFICE) -f dotx $<
%.odt: %.org
	$(ORG2OFFICE) -f odt $<
%.rtf: %.org
	$(ORG2OFFICE) -f rtf $<
%.html: %.org
	$(ORG2OFFICE) -f html $<
%.md: %.org
	$(ORG2OFFICE) -f md $<
%.txt: %.org
	$(ORG2OFFICE) -f txt $<
%.tex: %.org
	$(ORG2OFFICE) -f tex $<
%.ppsx: %.org
	$(ORG2OFFICE) -f ppsx $<
%.xlsm: %.org
	$(ORG2OFFICE) -f xlsm $<
%.csv: %.org
	$(ORG2OFFICE) -f csv $<
%.tsv: %.org
	$(ORG2OFFICE) -f tsv $<

# Targets that share an extension are built by name: org2office -f slides-pdf FILE.org
