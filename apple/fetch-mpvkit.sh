#!/usr/bin/env bash
# Downloads MPVKit (libmpv + FFmpeg and friends for iOS, github.com/mpvkit/MPVKit) into apple/third_party/mpvkit/ as
# .xcframework folders. The list of files is read from MPVKit's own Package.swift at a fixed version, LGPL set
# (no "-GPL" parts, no Samba client; LuaJIT is macOS only). apple/project.yml links them into the iPhone app.
set -euo pipefail
MPVKIT_TAG="${MPVKIT_TAG:-1.1.0-n9.0.2}"
ROOT="$(cd "$(dirname "$0")" && pwd)"
OUT="$ROOT/third_party/mpvkit"
mkdir -p "$OUT"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
curl -fsSL --retry 3 --retry-delay 5 -o "$TMP/Package.swift" \
  "https://raw.githubusercontent.com/mpvkit/MPVKit/$MPVKIT_TAG/Package.swift"
grep -o 'url: "[^"]*\.xcframework\.zip"' "$TMP/Package.swift" | sed 's/^url: "//; s/"$//' \
  | grep -v -- '-GPL\.xcframework' | grep -v -E '/(Libsmbclient|Libluajit)\.xcframework' | sort -u > "$TMP/urls"
echo "== MPVKit $MPVKIT_TAG: $(wc -l < "$TMP/urls") frameworks"
while read -r url; do
  name="$(basename "$url" .zip)"
  if [ -d "$OUT/$name" ]; then continue; fi
  curl -fsSL --retry 3 --retry-delay 5 --retry-all-errors -o "$TMP/f.zip" "$url"
  unzip -q -o "$TMP/f.zip" -d "$TMP/x"
  found="$(find "$TMP/x" -maxdepth 3 -type d -name "$name" | head -n1)"
  [ -n "$found" ] || { echo "== $name not found in $url"; exit 1; }
  mv "$found" "$OUT/$name"
  rm -rf "$TMP/x" "$TMP/f.zip"
  echo "   $name"
done < "$TMP/urls"
