#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
#
# Install rex-html from a GitHub release, or from a release directory on
# this machine. No sudo. No change to shell configuration.
#
#   install.sh                  install the latest release
#   install.sh v0.1.12          install that release
#   install.sh --from DIR       install from DIR, which holds the archive
#                               and SHA256SUMS that "make release" writes
set -eu

fail() {
    printf 'rex-html install: %s\n' "$*" >&2
    exit 1
}

usage='usage: install.sh [vMAJOR.MINOR.PATCH | --from DIR]'
from=
tag=
case $# in
    0) ;;
    1) tag=$1 ;;
    2) [ "$1" = --from ] || fail "$usage"; from=$2 ;;
    *) fail "$usage" ;;
esac

case "$(uname -s):$(uname -m)" in
    Darwin:arm64) ;;
    *) fail 'rex-html needs macOS on Apple Silicon. It draws pages with the WebKit of macOS.' ;;
esac
[ -n "${HOME:-}" ] || fail 'HOME is not set.'
command -v shasum >/dev/null 2>&1 || fail 'The SHA-256 check needs shasum.'

repo=${REX_HTML_REPO:-unravel-team/rex-html}
case $repo in
    -*|*..*|*[!A-Za-z0-9_./-]*|*/*/*|/*|*/) fail 'Expected REX_HTML_REPO=owner/repository.' ;;
    */*) ;;
    *) fail 'Expected REX_HTML_REPO=owner/repository.' ;;
esac
access='For a private repository, run "gh auth login" and make sure that your account can read it.'

work=$(mktemp -d "${TMPDIR:-/tmp}/rex-html-install.XXXXXXXX") || fail 'Cannot create a temporary directory.'
staged=
cleanup() {
    rm -rf "$work"
    if [ -n "$staged" ]; then rm -rf "$staged"; fi
}
trap cleanup 0
trap 'exit 1' HUP INT TERM

get() {
    curl --disable --proto '=https' --proto-redir '=https' --connect-timeout 5 --max-time 180 -fsSL "$@"
}

if [ -n "$from" ]; then
    [ -f "$from/SHA256SUMS" ] || fail "There is no SHA256SUMS in $from."
    asset=$(awk '$2 ~ /^rex-html_[0-9]+\.[0-9]+\.[0-9]+_darwin_arm64\.tar\.gz$/ {print $2; count++} END {if (count != 1) exit 1}' "$from/SHA256SUMS") ||
        fail "SHA256SUMS in $from does not name one rex-html archive for this machine."
    cp "$from/SHA256SUMS" "$from/$asset" "$work/" || fail "Cannot read $asset in $from."
else
    if [ -z "$tag" ]; then
        tag=$(get "https://api.github.com/repos/$repo/releases/latest" 2>/dev/null | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -n 1) || tag=
        [ -n "$tag" ] || tag=$(gh api "repos/$repo/releases/latest" --jq .tag_name 2>/dev/null) || fail "Cannot find the latest release. $access"
    fi
    case $tag in
        v*[!0-9.]*|v*..*|v.*|v*.) fail 'Expected a release tag such as v0.1.12.' ;;
        v[0-9]*.[0-9]*.[0-9]*) ;;
        *) fail 'Expected a release tag such as v0.1.12.' ;;
    esac
    asset=rex-html_${tag#v}_darwin_arm64.tar.gz
    for file in "$asset" SHA256SUMS; do
        get -o "$work/$file" "https://github.com/$repo/releases/download/$tag/$file" 2>/dev/null ||
            gh release download "$tag" --repo "$repo" --pattern "$file" --dir "$work" 2>/dev/null ||
            fail "Cannot download $file. $access"
    done
fi

expected=$(awk -v asset="$asset" '$2 == asset {print $1; count++} END {if (count != 1) exit 1}' "$work/SHA256SUMS") ||
    fail "SHA256SUMS has no single line for $asset."
actual=$(shasum -a 256 "$work/$asset")
actual=${actual%% *}
[ "$actual" = "$expected" ] || fail "The SHA-256 of $asset is wrong. Nothing was installed."

bindir=${BINDIR:-$HOME/.local/bin}
mkdir -p "$bindir"
[ ! -d "$bindir/rex-html" ] || fail "$bindir/rex-html is a directory."
staged=$(mktemp -d "$bindir/.rex-html.XXXXXXXX")
tar -xOzf "$work/$asset" rex-html > "$staged/rex-html" || fail "Cannot read rex-html from $asset."
[ -s "$staged/rex-html" ] || fail "$asset holds no rex-html executable."
chmod 0755 "$staged/rex-html"
mv -f "$staged/rex-html" "$bindir/rex-html"

printf 'Installed %s in %s\n' "${asset%_darwin_arm64.tar.gz}" "$bindir"
printf 'To add the Rex action, run: rex-html setup\n'
case :${PATH:-}: in
    *:"$bindir":*) ;;
    *) printf 'Warning: %s is not on PATH. Add it to the PATH of your shell.\n' "$bindir" >&2 ;;
esac
