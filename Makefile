EMACS ?= emacs
CARGO ?= cargo
CARGO_FLAGS ?=
BATCH = $(EMACS) --batch -Q -L lisp -L test \
	  --eval '(setq office-reader-module-directory (expand-file-name "test-modules/" temporary-file-directory))'

# Each rust/<fmt>-dyn is a standalone Cargo project (own lock file and
# [patch.crates-io]); `make module-<fmt>` builds it and copies the library
# to lisp/office-reader-<fmt>-dyn<module-file-suffix>.
FORMATS := $(sort $(patsubst rust/%-dyn,%,$(wildcard rust/*-dyn)))

UNAME_S := $(shell uname -s)
ifeq ($(UNAME_S),Darwin)
  CARGO_LIB_EXT := dylib
else
  CARGO_LIB_EXT := so
endif
MODULE_SUFFIX := $(shell $(EMACS) --batch -Q --eval '(princ module-file-suffix)' 2>/dev/null)
ifeq ($(MODULE_SUFFIX),)
  MODULE_SUFFIX := .$(CARGO_LIB_EXT)
endif

# A module whose rust/<fmt>-dyn/rust-toolchain.toml pins a Rust release is built and tested with it
# (cargo run from here would not find the file).
toolchain = $(shell sed -n 's/^channel *= *"\(.*\)"/\1/p' rust/$(1)-dyn/rust-toolchain.toml 2>/dev/null)
with_toolchain = $(if $(call toolchain,$(1)),RUSTUP_TOOLCHAIN=$(call toolchain,$(1)) )

COMMAND_MAP_TESTS = test/office-reader-command-map-test.el \
	test/office-reader-command-map-render-test.el \
	test/office-reader-import-catalog-test.el
ELISP_TESTS = $(filter-out $(COMMAND_MAP_TESTS),$(wildcard test/*-test.el))

.PHONY: test test-command-map test-elisp test-rust modules command-map-docs clean ci ci-fast ci-linux

test: test-command-map test-elisp test-rust

test-command-map:
	$(BATCH) $(addprefix -l ,$(COMMAND_MAP_TESTS)) -f ert-run-tests-batch-and-exit

# Tests load modules from this checkout (lisp/, rust/*/target), never the
# user's download directory.  Module-backed tests skip when their module is not built; list formats in
# OFFICE_READER_REQUIRE_MODULES (e.g. "hwp pdf") to make a missing one fail.
# stdin is closed so a prompt no test answers fails at once instead of waiting.
test-elisp:
	$(BATCH) $(addprefix -l ,$(ELISP_TESTS)) -f ert-run-tests-batch-and-exit < /dev/null

test-rust:
	set -e; for dir in rust/office-common rust/odf-writer $(wildcard rust/*-dyn); do \
	  tc=$$(sed -n 's/^channel *= *"\(.*\)"/\1/p' $$dir/rust-toolchain.toml 2>/dev/null || true); \
	  RUSTUP_TOOLCHAIN=$${tc:-$$RUSTUP_TOOLCHAIN} $(CARGO) test --release --manifest-path $$dir/Cargo.toml $(CARGO_FLAGS); \
	done

module-%:
	$(call with_toolchain,$*)$(CARGO) build --release --manifest-path rust/$*-dyn/Cargo.toml $(CARGO_FLAGS)
	rm -f lisp/office-reader-$*-dyn$(MODULE_SUFFIX)
	cp rust/$*-dyn/target/release/liboffice_reader_$*_dyn.$(CARGO_LIB_EXT) \
	  lisp/office-reader-$*-dyn$(MODULE_SUFFIX)

modules: $(addprefix module-,$(FORMATS))

command-map-docs:
	$(BATCH) -l office-reader-command-map-render -f office-reader-command-map-render-all

clean:
	rm -f lisp/office-reader-*-dyn.so lisp/office-reader-*-dyn.dylib lisp/*.elc

# Local CI targets (GitHub Actions CI only runs on v* tags).
ci:
	tools/local-ci.sh

ci-fast:
	tools/local-ci.sh --skip-build --skip-rust-tests --skip-symbols

ci-linux:
	tools/local-ci.sh --linux --lisp-only
