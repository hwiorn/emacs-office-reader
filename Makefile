EMACS ?= emacs
BATCH = $(EMACS) --batch -Q -L lisp -L test

.PHONY: test test-command-map command-map-docs

test: test-command-map

test-command-map:
	$(BATCH) -l test/office-reader-command-map-test.el \
	  -l test/office-reader-command-map-render-test.el \
	  -l test/office-reader-import-catalog-test.el \
	  -f ert-run-tests-batch-and-exit

command-map-docs:
	$(BATCH) -l office-reader-command-map-render -f office-reader-command-map-render-all
