#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
#
# Test install.sh with a release directory on this machine. No network.
#   test-install.sh INSTALL_SH
set -eu

install=$1
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

fail() {
    echo "test-install: $*" >&2
    exit 1
}

[[ $(uname -s):$(uname -m) == Darwin:arm64 ]] || { echo "test-install: skipped, not macOS on Apple Silicon" >&2; exit 0; }

release=$tmp/release
mkdir -p "$release/pack" "$tmp/home"
printf '#!/bin/sh\necho stand-in\n' >"$release/pack/rex-html"
asset=rex-html_0.1.7_darwin_arm64.tar.gz
tar -czf "$release/$asset" -C "$release/pack" rex-html
(cd "$release" && shasum -a 256 "$asset" >SHA256SUMS)

run() {
    HOME=$tmp/home BINDIR=$tmp/bin PATH=$tmp/bin:/usr/bin:/bin sh "$install" "$@"
}

out=$(run --from "$release" 2>"$tmp/err") || fail "install failed: $(cat "$tmp/err")"
[[ $out == "Installed rex-html_0.1.7 in $tmp/bin"$'\n'"To add the Rex action, run: rex-html setup" ]] || fail "install printed: $out"
[[ ! -s $tmp/err ]] || fail "install wrote to stderr: $(cat "$tmp/err")"
[[ -x $tmp/bin/rex-html && $("$tmp/bin/rex-html") == stand-in ]] || fail "the executable is not installed"
[[ -z $(find "$tmp/bin" -name '.rex-html.*') ]] || fail "install left a staging directory"

# An archive that does not match its checksum is refused.
printf 'changed' >>"$release/$asset"
rm "$tmp/bin/rex-html"
if run --from "$release" >"$tmp/out" 2>"$tmp/err"; then fail "install accepted a wrong checksum"; fi
grep -q "The SHA-256 of $asset is wrong. Nothing was installed." "$tmp/err" || fail "wrong checksum printed: $(cat "$tmp/err")"
[[ ! -e $tmp/bin/rex-html ]] || fail "install wrote the executable after a wrong checksum"

if run --from "$tmp/home" >"$tmp/out" 2>"$tmp/err"; then fail "install accepted a directory with no release"; fi
grep -q "There is no SHA256SUMS" "$tmp/err" || fail "missing release printed: $(cat "$tmp/err")"
if run one two three >"$tmp/out" 2>"$tmp/err"; then fail "install accepted three arguments"; fi
grep -q "usage: install.sh" "$tmp/err" || fail "bad arguments printed: $(cat "$tmp/err")"
