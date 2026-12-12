# Pattern rules that fill office documents from Org files and templates,
# rebuilding only what is stale.  Include it from a project Makefile, or run
# it directly:
#
#   make -f /path/to/tools/org2office-merge.mk letters.merged
#
# A target NAME.merged is built from NAME.org (and the templates it names:
# list them in NAME.merged: if make should notice a changed template too;
# the script itself also compares the output files with the template dates).
# The stamp file records the run; the documents are the outputs of the
# #+TEMPLATE_OUTPUT: / #+MERGE_OUTPUT: keywords.
#
# ORG2OFFICE_MERGE names the script (default: org2office-merge next to this file).
ORG2OFFICE_MERGE ?= $(dir $(lastword $(MAKEFILE_LIST)))org2office-merge

%.merged: %.org
	$(ORG2OFFICE_MERGE) $<
	@touch $@
