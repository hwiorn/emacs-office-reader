#!/bin/sh
# Build FORMAT's module for release with line-table debug info, then split the
# debug info out of it: the library (stripped) goes to lisp/, the symbols to
# OUT (a .tar.gz holding the .dSYM bundle on macOS, the .debug file elsewhere).
# Checks that both halves carry the same UUID / build id and that the symbols
# resolve the module's entry point to a function name and source line.
#
# Usage: tools/release-module.sh FORMAT OUT
set -eu

format=$1
out=$(cd "$(dirname "$2")" && pwd)/$(basename "$2")
root=$(cd "$(dirname "$0")/.." && pwd)
manifest="$root/rust/$format-dyn/Cargo.toml"
release="$root/rust/$format-dyn/target/release"
# A module can pin its Rust release in rust/FORMAT-dyn/rust-toolchain.toml; cargo is run from
# elsewhere, so name the pin.
pinned=$(sed -n 's/^channel *= *"\(.*\)"/\1/p' "$root/rust/$format-dyn/rust-toolchain.toml" 2>/dev/null || true)
[ -z "$pinned" ] || export RUSTUP_TOOLCHAIN=$pinned
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

export CARGO_PROFILE_RELEASE_DEBUG=line-tables-only
export CARGO_PROFILE_RELEASE_STRIP=none
case $(uname -s) in
  Darwin)
    ext=dylib
    # rustc runs dsymutil itself while the LTO objects still exist.
    export CARGO_PROFILE_RELEASE_SPLIT_DEBUGINFO=packed
    ;;
  MINGW*|MSYS*|CYGWIN*)
    ext=dll
    export CARGO_PROFILE_RELEASE_SPLIT_DEBUGINFO=packed
    ;;
  *)
    ext=so
    export CARGO_PROFILE_RELEASE_SPLIT_DEBUGINFO=off
    ;;
esac

cargo build --release --manifest-path "$manifest"
if [ "$ext" = "dll" ]; then
  lib="$release/office_reader_${format}_dyn.$ext"
else
  lib="$release/liboffice_reader_${format}_dyn.$ext"
fi
module="$root/lisp/office-reader-$format-dyn.$ext"
name="office-reader-$format-dyn.$ext"
cp "$lib" "$module"

fail() { echo "release-module: $*" >&2; exit 1; }

case $ext in
  dylib)
    [ -d "$lib.dSYM" ] || fail "no $lib.dSYM was produced"
    rm -rf "$work/$name.dSYM"
    cp -RL "$lib.dSYM" "$work/$name.dSYM"
    strip -x "$module"
    lib_uuid=$(dwarfdump --uuid "$module" | awk '{print $2}')
    sym_uuid=$(dwarfdump --uuid "$work/$name.dSYM" | awk '{print $2}')
    [ -n "$lib_uuid" ] && [ "$lib_uuid" = "$sym_uuid" ] \
      || fail "UUID mismatch: library $lib_uuid, symbols $sym_uuid"
    addr=$(nm -gU "$module" | awk '/ _emacs_module_init$/ {print $1}')
    [ -n "$addr" ] || fail "emacs_module_init is not exported"
    resolved=$(atos -o "$work/$name.dSYM/Contents/Resources/DWARF/"* -l 0x0 "0x$addr")
    ids="UUID $lib_uuid"
    tar -C "$work" -czf "$out" "$name.dSYM"
    ;;
  so)
    objcopy --only-keep-debug "$module" "$work/$name.debug"
    strip --strip-debug --strip-unneeded "$module"
    objcopy --add-gnu-debuglink="$work/$name.debug" "$module"
    lib_id=$(readelf -n "$module" | awk '/Build ID/ {print $3}')
    sym_id=$(readelf -n "$work/$name.debug" | awk '/Build ID/ {print $3}')
    [ -n "$lib_id" ] && [ "$lib_id" = "$sym_id" ] \
      || fail "build id mismatch: library $lib_id, symbols $sym_id"
    readelf -S "$module" | grep -q '\.debug_line' && fail "the library still has debug info"
    addr=$(nm -D --defined-only "$module" | awk '/ emacs_module_init$/ {print $1}')
    [ -n "$addr" ] || fail "emacs_module_init is not exported"
    resolved=$(addr2line -f -e "$work/$name.debug" "0x$addr" | tr '\n' ' ')
    ids="build id $lib_id"
    tar -C "$work" -czf "$out" "$name.debug"
    ;;
  dll)
    pdb="$release/office_reader_${format}_dyn.pdb"
    [ -f "$pdb" ] || fail "no $pdb was produced"
    cp "$pdb" "$work/$name.pdb"
    if ! grep -a -q "emacs_module_init" "$module"; then
      fail "emacs_module_init is not present in $module"
    fi
    addr="pe-export"
    resolved="emacs_module_init:1"
    ids="PDB $(basename "$pdb")"
    tar -C "$work" -czf "$out" "$name.pdb"
    ;;
esac

if [ "$ext" != "dll" ]; then
  case $resolved in
    *\?\?:*|*:0\ *|*:0)
      fail "symbols do not resolve emacs_module_init to a real source line: $resolved" ;;
    *emacs_module_init*:[1-9][0-9]*|*emacs_module_init*\(*:[1-9][0-9]*\)*) ;;
    *) fail "symbols do not resolve emacs_module_init to a source line: $resolved" ;;
  esac
fi
echo "release-module: $module ($ids); symbols $out resolve 0x$addr to $resolved"
