#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
#
# Pack bin/rex-html into a release archive with its checksum.
#   package.sh VERSION
# Writes dist/rex-html_VERSION_darwin_arm64.tar.gz and dist/SHA256SUMS.
# It does not tag, push or publish.
set -Eeu -o pipefail

(($# == 1)) || { echo "usage: package.sh VERSION" >&2; exit 2; }
version=$1
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

if [[ $(uname -s):$(uname -m) != Darwin:arm64 ]]; then
	echo "A release builds on macOS on Apple Silicon only." >&2
	exit 2
fi
[[ -x $root/bin/rex-html ]] || { echo "Run make build first: bin/rex-html is missing." >&2; exit 2; }
[[ $("$root/bin/rex-html" --version) == "$version" ]] || { echo "bin/rex-html is not version $version." >&2; exit 2; }

asset=rex-html_${version}_darwin_arm64.tar.gz
pack=$(mktemp -d)
trap 'rm -rf -- "$pack"' EXIT
install -m 755 "$root/bin/rex-html" "$pack/rex-html"
cp "$root/LICENSE" "$root/NOTICE" "$pack/"

mkdir -p "$root/dist"
tar -czf "$root/dist/$asset" -C "$pack" rex-html LICENSE NOTICE
(cd "$root/dist" && shasum -a 256 "$asset" >SHA256SUMS)
echo "Wrote dist/$asset and dist/SHA256SUMS. Nothing is tagged, pushed or published."
