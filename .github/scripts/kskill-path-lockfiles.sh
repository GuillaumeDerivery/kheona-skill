#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL was
# not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.
# Brings each pubspec.lock's path dependencies to the version now in the package they point at. release-please bumps a
# package's `version:` in its pubspec.yaml, but a package of the same repository that depends on it through `path:`
# keeps the old version in its committed lockfile, and `pub get --enforce-lockfile` then refuses it (exit 65).
# In each lockfile, only the `version:` line of a `source: path` entry with `relative: true` changes, to the referenced
# package's pubspec.yaml `version:`: hosted, git and sdk entries, absolute paths and everything else stay byte for byte.
# A pure text rewrite: no Flutter or Dart SDK, no network, no code from the repository runs. Idempotent.
#
# Usage, from the repository root: bash .github/scripts/kskill-path-lockfiles.sh [package-dir...]
# With no argument: the root and every `.kheona.json` `workflows.ci.packages` path. A folder without pubspec.lock is
# skipped. Prints each rewritten lockfile, one per line; nothing when every lockfile is already current. Exit 1 on a
# bad `.kheona.json`.
set -euo pipefail

if [ "$#" -gt 0 ]; then
  dirs=("$@")
else
  dirs=(.)
  if [ -f .kheona.json ]; then
    jq empty .kheona.json 2>/dev/null || { echo "::error file=.kheona.json::not valid JSON" >&2; exit 1; }
    while IFS= read -r p; do [ -z "$p" ] || dirs+=("$p"); done < <(
      jq -r '(.workflows.ci.packages // [])[] | if type == "string" then . else (.path // empty) end' .kheona.json)
  fi
fi

# The `version:` of a pubspec.yaml, without quotes or a trailing comment; empty when it has none.
pubspec_version() {
  [ -f "$1" ] || return 0
  sed -n 's/^version:[[:space:]]*//p' "$1" 2>/dev/null | head -n 1 |
    sed -e 's/[[:space:]]#.*$//' -e 's/[[:space:]]*$//' -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'\$/\1/"
}

for dir in "${dirs[@]}"; do
  dir=${dir%/}; [ -n "$dir" ] || dir=.
  lock="$dir/pubspec.lock"
  [ -f "$lock" ] || continue
  # One line per relative path entry of `packages:`: <line of its version:> TAB <current version> TAB <path>.
  entries=$(awk '
    function flush() {
      if (name != "" && source == "path" && relative == "true" && vline > 0) printf "%d\t%s\t%s\n", vline, ver, path
      name = ""; source = ""; relative = ""; path = ""; ver = ""; vline = 0
    }
    function unquote(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); if (s ~ /^".*"$/ || s ~ /^\047.*\047$/) s = substr(s, 2, length(s) - 2); return s }
    /^[^ \t#]/ { flush(); inpk = ($0 ~ /^packages:[ \t]*$/); next }
    !inpk { next }
    /^  [^ \t#]/ { flush(); name = $0; next }
    /^    source:/ { v = $0; sub(/^    source:/, "", v); source = unquote(v); next }
    /^    version:/ { v = $0; sub(/^    version:/, "", v); ver = unquote(v); vline = NR; next }
    /^      path:/ { v = $0; sub(/^      path:/, "", v); path = unquote(v); next }
    /^      relative:/ { v = $0; sub(/^      relative:/, "", v); relative = unquote(v); next }
    END { flush() }
  ' "$lock")
  [ -n "$entries" ] || continue
  edits=""
  while IFS=$'\t' read -r line current path; do
    want=$(pubspec_version "$dir/$path/pubspec.yaml")
    # Only a plain version (semver, build and pre-release included) is written: nothing else reaches the file.
    [[ "$want" =~ ^[0-9A-Za-z.+-]+$ ]] || continue
    [ "$want" != "$current" ] || continue
    edits+="$line"$'\t'"$want"$'\n'
  done <<<"$entries"
  [ -n "$edits" ] || continue
  KSKILL_EDITS="$edits" awk '
    BEGIN { n = split(ENVIRON["KSKILL_EDITS"], e, "\n"); for (i = 1; i <= n; i++) if (split(e[i], f, "\t") == 2) to[f[1]] = f[2] }
    (FNR in to) { print "    version: \"" to[FNR] "\""; next }
    { print }
  ' "$lock" > "$lock.kskill-tmp"
  mv "$lock.kskill-tmp" "$lock"
  echo "$lock"
done
