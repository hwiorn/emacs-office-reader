#!/usr/bin/env bash
# Local CI runner mirroring .github/workflows/ci.yml on macOS or Linux (Docker).
#
# Usage: tools/local-ci.sh [OPTIONS]
#   --linux             Run inside an Ubuntu Docker container (mirrors ubuntu-latest)
#   --lisp-only         Run only command-map + isolated pure-Lisp ERT tests
#   --format FMT        Test only FMT (repeatable; default: all rust/*-dyn)
#   --skip-build        Reuse existing lisp/office-reader-<fmt>-dyn.{dylib,so}
#   --skip-rust-tests   Skip cargo test steps
#   --skip-symbols      Skip tools/release-module.sh epub split-symbol check
#   --per-module        Run ERT once per module in isolation (mirrors CI matrix)
#   --strict-env        Require script fonts and spelling dictionaries
#   --rebuild-image     Rebuild the cached Ubuntu Docker image (--linux only)
#   -h, --help          Show this help
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

LINUX=0
LISP_ONLY=0
SKIP_BUILD=0
SKIP_RUST_TESTS=0
SKIP_SYMBOLS=0
PER_MODULE=0
STRICT_ENV=0
REBUILD_IMAGE=0
FORMATS=()

usage() {
  sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
  case "$1" in
    --linux) LINUX=1 ;;
    --lisp-only) LISP_ONLY=1 ;;
    --format)
      [ $# -ge 2 ] || { echo "local-ci: --format requires a value" >&2; exit 2; }
      FORMATS+=("$2")
      shift
      ;;
    --skip-build) SKIP_BUILD=1 ;;
    --skip-rust-tests) SKIP_RUST_TESTS=1 ;;
    --skip-symbols) SKIP_SYMBOLS=1 ;;
    --per-module) PER_MODULE=1 ;;
    --strict-env) STRICT_ENV=1 ;;
    --rebuild-image) REBUILD_IMAGE=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "local-ci: unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

# ---------------------------------------------------------------------------
# Docker Linux mode
# ---------------------------------------------------------------------------
if [ "$LINUX" -eq 1 ]; then
  if [ "$SKIP_BUILD" -eq 1 ] && [ "$LISP_ONLY" -eq 0 ]; then
    echo "local-ci: --linux cannot be combined with --skip-build (container needs Linux .so modules)" >&2
    exit 2
  fi
  command -v docker >/dev/null 2>&1 || {
    echo "local-ci: docker not found on PATH" >&2
    exit 1
  }

  LISP_IMAGE="emacs-office-reader-ci:ubuntu-lisp"
  FULL_IMAGE="emacs-office-reader-ci:ubuntu-full"
  if [ "$LISP_ONLY" -eq 1 ]; then
    TARGET_IMAGE="$LISP_IMAGE"
  else
    TARGET_IMAGE="$FULL_IMAGE"
  fi

  ensure_lisp_image() {
    if [ "$REBUILD_IMAGE" -eq 1 ] || ! docker image inspect "$LISP_IMAGE" >/dev/null 2>&1; then
      echo "==> Building Docker image $LISP_IMAGE (Ubuntu + emacs-nox + fonts + hunspell)..."
      docker build -t "$LISP_IMAGE" - <<'DOCKERFILE'
FROM ubuntu:latest
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates curl git make jq binutils \
      pkg-config libfontconfig1-dev libfreetype6-dev libasound2-dev \
      fonts-noto-cjk fonts-noto-core \
      emacs-nox hunspell-en-us wamerican \
      build-essential \
    && rm -rf /var/lib/apt/lists/*
DOCKERFILE
    fi
  }

  ensure_full_image() {
    ensure_lisp_image
    if [ "$REBUILD_IMAGE" -eq 1 ] || ! docker image inspect "$FULL_IMAGE" >/dev/null 2>&1; then
      echo "==> Building Docker image $FULL_IMAGE (+ rustup stable & 1.100.0)..."
      docker build -t "$FULL_IMAGE" - <<DOCKERFILE
FROM ${LISP_IMAGE}
ENV RUSTUP_HOME=/usr/local/rustup CARGO_HOME=/usr/local/cargo PATH=/usr/local/cargo/bin:\$PATH
RUN curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs \
      | sh -s -- -y --profile minimal --default-toolchain stable \
    && rustup toolchain install 1.100.0 --profile minimal \
    && rustc --version && cargo --version
DOCKERFILE
    fi
  }

  if [ "$LISP_ONLY" -eq 1 ]; then
    ensure_lisp_image
  else
    ensure_full_image
  fi

  INNER_ARGS=()
  [ "$LISP_ONLY" -eq 1 ] && INNER_ARGS+=(--lisp-only)
  [ "$SKIP_BUILD" -eq 1 ] && INNER_ARGS+=(--skip-build)
  [ "$SKIP_RUST_TESTS" -eq 1 ] && INNER_ARGS+=(--skip-rust-tests)
  [ "$SKIP_SYMBOLS" -eq 1 ] && INNER_ARGS+=(--skip-symbols)
  [ "$PER_MODULE" -eq 1 ] && INNER_ARGS+=(--per-module)
  [ "$STRICT_ENV" -eq 1 ] && INNER_ARGS+=(--strict-env)
  for f in "${FORMATS[@]+"${FORMATS[@]}"}"; do
    INNER_ARGS+=(--format "$f")
  done

  echo "==> Running local CI inside $TARGET_IMAGE..."
  docker run --rm \
    -v "$ROOT:/src:ro" \
    -v "emacs-office-reader-cargo-registry:/usr/local/cargo/registry" \
    -v "emacs-office-reader-cargo-git:/usr/local/cargo/git" \
    -v "emacs-office-reader-linux-target:/cache/target" \
    "$TARGET_IMAGE" \
    bash -c '
      set -euo pipefail
      mkdir -p /work
      # Copy working tree without host build artifacts, host dylibs, or .git
      tar -C /src \
        --exclude="./.git" \
        --exclude="./.claude" \
        --exclude="./.happier" \
        --exclude="./.omnia" \
        --exclude="./rust/*/target" \
        --exclude="./lisp/*.dylib" \
        --exclude="./lisp/*.so" \
        --exclude="./lisp/*.elc" \
        -cf - . | tar -C /work -xf -
      for crate_toml in /work/rust/*/Cargo.toml; do
        crate_dir=$(dirname "$crate_toml")
        crate_name=$(basename "$crate_dir")
        mkdir -p "/cache/target/$crate_name"
        ln -sfn "/cache/target/$crate_name" "$crate_dir/target"
      done
      cd /work
      exec bash tools/local-ci.sh "$@"
    ' -- "${INNER_ARGS[@]+"${INNER_ARGS[@]}"}"
  exit $?
fi

# ---------------------------------------------------------------------------
# Native execution (macOS or Linux)
# ---------------------------------------------------------------------------
if [ "${#FORMATS[@]}" -eq 0 ]; then
  for d in rust/*-dyn; do
    [ -d "$d" ] || continue
    FORMATS+=("$(basename "$d" -dyn)")
  done
fi

case "$(uname -s)" in
  Darwin) MOD_EXT="dylib" ;;
  *)      MOD_EXT="so" ;;
esac

TMP_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/office-reader-local-ci.XXXXXX")
trap 'rm -rf "$TMP_ROOT"' EXIT

RESULTS=()
FAILURES=0

record_step() {
  local name=$1 status=$2 secs=$3
  RESULTS+=("$(printf '%-36s  %-6s  %4ds' "$name" "$status" "$secs")")
  [ "$status" = "PASS" ] || FAILURES=$((FAILURES + 1))
}

run_step() {
  local name=$1
  shift
  echo ""
  echo "================================================================"
  echo "==> $name"
  echo "================================================================"
  local t0=$SECONDS
  if "$@"; then
    record_step "$name" "PASS" $((SECONDS - t0))
  else
    record_step "$name" "FAIL" $((SECONDS - t0))
  fi
}

# Build a lightweight symlinked workspace whose lisp/ contains ONLY the
# requested dynamic modules (or none when no format args are passed).
make_isolated_tree() {
  local dir=$1
  shift
  mkdir -p "$dir/lisp" "$dir/test"
  cp "$ROOT/Makefile" "$dir/Makefile"
  for item in command-map docs; do
    [ -e "$ROOT/$item" ] && ln -s "$ROOT/$item" "$dir/$item"
  done
  [ -d "$ROOT/tools" ] && cp -R "$ROOT/tools" "$dir/tools"
  for f in "$ROOT"/lisp/*.el; do
    cp "$f" "$dir/lisp/$(basename "$f")"
  done
  for f in "$ROOT"/test/*.el; do
    cp "$f" "$dir/test/$(basename "$f")"
  done
  for sub in "$ROOT"/test/*; do
    [ -d "$sub" ] && ln -s "$sub" "$dir/test/$(basename "$sub")"
  done
  for fmt in "$@"; do
    local mod="$ROOT/lisp/office-reader-${fmt}-dyn.${MOD_EXT}"
    if [ -f "$mod" ]; then
      ln -s "$mod" "$dir/lisp/$(basename "$mod")"
    fi
  done
}

run_elisp_env() {
  local dir=$1 req=$2
  local empty_mods="$dir/empty-modules"
  mkdir -p "$empty_mods"
  local env_args=("OFFICE_READER_REQUIRE_MODULES=$req")
  if [ "$STRICT_ENV" -eq 1 ]; then
    env_args+=("OFFICE_READER_REQUIRE_SCRIPT_FONTS=1" "OFFICE_READER_REQUIRE_DICTIONARIES=1")
  fi
  (cd "$dir" && env "${env_args[@]}" make test-elisp \
    "BATCH=\$(EMACS) --batch -Q -L lisp -L test --eval '(setq office-reader-module-directory \"$empty_mods\")'")
}

# 1. Command map tests
run_step "command-map tests" make test-command-map

# 2. Pure Lisp ERT tests (no modules loaded — mirrors `lisp` CI job)
if [ "$LISP_ONLY" -eq 1 ]; then
  iso_lisp="$TMP_ROOT/iso-lisp"
  make_isolated_tree "$iso_lisp"
  run_step "elisp tests (no modules)" run_elisp_env "$iso_lisp" ""
else
  # 3. Shared Rust crates
  if [ "$SKIP_RUST_TESTS" -eq 0 ]; then
    run_step "rust: office-common" \
      cargo test --release --manifest-path rust/office-common/Cargo.toml
    if [ -f rust/odf-writer/Cargo.toml ]; then
      run_step "rust: odf-writer" \
        cargo test --release --manifest-path rust/odf-writer/Cargo.toml
    fi
  fi

  # 4. Per-module build & Rust tests
  for fmt in "${FORMATS[@]}"; do
    if [ "$SKIP_BUILD" -eq 0 ]; then
      run_step "build: $fmt" make "module-$fmt"
    else
      if [ ! -f "$ROOT/lisp/office-reader-${fmt}-dyn.${MOD_EXT}" ]; then
        echo "local-ci: --skip-build given but lisp/office-reader-${fmt}-dyn.${MOD_EXT} is missing" >&2
        record_step "build: $fmt (missing)" "FAIL" 0
        continue
      fi
    fi

    if [ "$SKIP_RUST_TESTS" -eq 0 ]; then
      tc=$(sed -n 's/^channel *= *"\(.*\)"/\1/p' "rust/${fmt}-dyn/rust-toolchain.toml" 2>/dev/null || true)
      if [ -n "$tc" ]; then
        run_step "rust: $fmt ($tc)" \
          env "RUSTUP_TOOLCHAIN=$tc" cargo test --release --manifest-path "rust/${fmt}-dyn/Cargo.toml"
      else
        run_step "rust: $fmt" \
          cargo test --release --manifest-path "rust/${fmt}-dyn/Cargo.toml"
      fi
    fi
  done

  # 5. ERT tests (combined or per-module isolated)
  if [ "$PER_MODULE" -eq 1 ]; then
    for fmt in "${FORMATS[@]}"; do
      iso="$TMP_ROOT/iso-$fmt"
      make_isolated_tree "$iso" "$fmt"
      run_step "elisp (isolated): $fmt" run_elisp_env "$iso" "$fmt"
    done
  else
    req="${FORMATS[*]}"
    iso_sel="$TMP_ROOT/iso-selected"
    make_isolated_tree "$iso_sel" "${FORMATS[@]}"
    run_step "elisp ($req)" run_elisp_env "$iso_sel" "$req"
  fi

  # 6. Split-symbols release check (epub)
  HAS_EPUB=0
  for fmt in "${FORMATS[@]}"; do
    [ "$fmt" = "epub" ] && HAS_EPUB=1
  done
  if [ "$SKIP_SYMBOLS" -eq 0 ] && [ "$SKIP_BUILD" -eq 0 ] && [ "$HAS_EPUB" -eq 1 ]; then
    run_step "release split-symbols (epub)" bash -c '
      set -euo pipefail
      sym="$1/epub-symbols.tar.gz"
      tools/release-module.sh epub "$sym"
      tar -tzf "$sym"
    ' _ "$TMP_ROOT"
    iso_epub="$TMP_ROOT/iso-epub-stripped"
    make_isolated_tree "$iso_epub" epub
    run_step "elisp (stripped epub)" run_elisp_env "$iso_epub" epub
  fi
fi

echo ""
echo "================================================================"
echo "Local CI Summary"
echo "================================================================"
for line in "${RESULTS[@]}"; do
  echo "  $line"
done
echo "================================================================"
if [ "$FAILURES" -gt 0 ]; then
  echo "RESULT: FAILED ($FAILURES step(s) failed)"
  exit 1
fi
echo "RESULT: PASSED (${#RESULTS[@]} step(s))"
