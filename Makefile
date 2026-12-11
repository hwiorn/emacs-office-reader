EMACS ?= emacs

.PHONY: test test-command-map

test: test-command-map

test-command-map:
	$(EMACS) --batch -Q -L lisp -L test -l test/office-reader-command-map-test.el -f ert-run-tests-batch-and-exit
