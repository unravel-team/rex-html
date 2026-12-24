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

# The same commit gives the same archive bytes: commit time on each file,
# owner 0, no gzip time stamp and no macOS extended attributes.
stamp=$(TZ=UTC git -C "$root" log -1 --format=%cd --date=format-local:%Y%m%d%H%M.%S)
TZ=UTC touch -t "$stamp" "$pack/rex-html" "$pack/LICENSE" "$pack/NOTICE"

mkdir -p "$root/dist"
COPYFILE_DISABLE=1 /usr/bin/tar --format ustar --uid 0 --gid 0 --numeric-owner --no-xattrs --no-mac-metadata \
	--options 'gzip:!timestamp' -czf "$root/dist/$asset" -C "$pack" rex-html LICENSE NOTICE
(cd "$root/dist" && shasum -a 256 "$asset" >SHA256SUMS)
echo "Wrote dist/$asset and dist/SHA256SUMS. Nothing is tagged, pushed or published."
