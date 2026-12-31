#!/usr/bin/env bash
# Ghostty's translate_c package pulls arocc from codeberg.org, which often drops
# connections. Put the same pinned commit from its author's GitHub repo into
# Zig's cache instead. Zig re-checks the package hash when it unpacks it. If a
# Ghostty bump changes the pin, this seeds an unused package and Zig falls back
# to codeberg: update both values from
# ThirdParty/ghostty/zig-pkg/translate_c-*/build.zig.zon.
set -euo pipefail
commit=d0c8c4d9c55daa7ef6e40cf0f630a5b5e900989b
hash=aro-0.0.0-JSD1QtuBNwCASyBtNF3pqTl_W3oAJQGEVyFAtrBSE_Pa

cache="$PWD/.build/ghostty/.zig-global-cache"
version="$(awk -F'"' '/\.minimum_zig_version[[:space:]]*=/ { print $2; exit }' ThirdParty/ghostty/build.zig.zon)"
zig="$(mise which --tool "zig@$version" zig)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$cache/p" "$work/pkg"
cd "$work"

# `zig fetch` drops the files the package's manifest leaves out.
export ZIG_GLOBAL_CACHE_DIR="$work/cache" ZIG_LOCAL_CACHE_DIR="$work/local"
got="$("$zig" fetch "https://github.com/Vexu/arocc/archive/$commit.tar.gz")"
[ "$got" = "$hash" ] || { echo "arocc hash is $got, expected $hash" >&2; exit 1; }

# The cached copy keeps the archive's top folder; Zig expects it gone.
tar xzf "$work/cache/p/$hash.tar.gz" -C "$work/pkg"
mv "$work/pkg/$hash/arocc-$commit" "$work/pkg/flat"
rm -rf "$work/pkg/$hash"
mv "$work/pkg/flat" "$work/pkg/$hash"
cd "$work/pkg"
# No ._ metadata files: they would change the hash.
find "$hash" -type f -print0 |
  COPYFILE_DISABLE=1 tar czf "$cache/p/$hash.tar.gz" --no-xattrs --no-mac-metadata --null -T -
echo "seeded $hash"
