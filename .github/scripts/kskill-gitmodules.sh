#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL was
# not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.
# The one reader of .gitmodules: which GitHub repository each submodule is, its URL being SSH (git@github.com:o/n,
# ssh://git@github.com/o/n), HTTPS (https://github.com/o/n) or RELATIVE (../n.git, ../n, ../../o/n), the last resolved
# against the repository's own owner/name as git does against its remote: `../lib.git` in o/app is o/lib. A relative
# URL is how one .gitmodules serves every organisation: each holds its own fork of the library, and a fork of the
# consumer (which inherits the file) resolves to its own organisation's library fork.
#
# Usage: kskill-gitmodules.sh [--file <.gitmodules>] [--self <owner/name>] <command> [<argument>]
#   list                 one line per submodule: <path><TAB><owner/name> (empty name: not a GitHub repository)
#   path-of <owner/name> the path of the submodule of that repository (case ignored); exit 1 when none
#   repo-of <path>       the owner/name of the submodule at that path; exit 1 when none or not on GitHub
#   uses <owner/name>    exit 0 when a submodule is that repository, else 1
#   uses-lib <owner/name>
#                        exit 0 when a submodule is that repository or one of the same name under this repository's
#                        own owner (that organisation's fork of the library), else 1
#   pin                  after `git submodule sync`, in a checkout: writes the absolute https://github.com/<o>/<n>.git
#                        of every relative URL into .git/config (submodule.<name>.url), so the clone does not depend on
#                        what `origin` is; never touches .gitmodules. No token is written: credentials come from the
#                        caller's GIT_CONFIG_* insteadOf rules.
# --self: the repository relative URLs resolve against; default $GITHUB_REPOSITORY, else the `origin` remote's
# owner/name. --file: default .gitmodules. KSKILL_GIT_BASE: what pin writes instead of https://github.com/ (tests only).
set -euo pipefail

file=.gitmodules self=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --file) file=${2:?--file needs a path}; shift 2 ;;
    --self) self=${2:?--self needs owner/name}; shift 2 ;;
    *) break ;;
  esac
done
cmd=${1:-}; arg=${2:-}

# owner/name of a GitHub URL, or of a relative one against $2; empty otherwise.
resolve() {
  local url=$1 base=$2 rest seg out
  url=${url%/}
  case "$url" in
    git@github.com:*) out=${url#git@github.com:} ;;
    ssh://git@github.com/*) out=${url#ssh://git@github.com/} ;;
    https://github.com/*) out=${url#https://github.com/} ;;
    ./* | ../*)
      [ -n "$base" ] || { echo ""; return; }
      # git: the URL is relative to the superproject's URL, https://github.com/<owner>/<name>.
      out=$base; rest=$url
      while [ -n "$rest" ]; do
        seg=${rest%%/*}
        if [ "$seg" = "$rest" ]; then rest=""; else rest=${rest#*/}; fi
        case "$seg" in
          . | "") ;;
          ..) case "$out" in */*) out=${out%/*} ;; *) out="" ;; esac ;;
          *) out=${out:+$out/}$seg ;;
        esac
      done ;;
    *) out="" ;;
  esac
  out=${out%.git}
  if [[ "$out" =~ ^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$ ]]; then echo "$out"; else echo ""; fi
}

if [ -z "$self" ]; then
  self=${GITHUB_REPOSITORY:-}
  if [ -z "$self" ]; then
    self=$(resolve "$(git remote get-url origin 2>/dev/null || true)" "")
  fi
fi
lower() { tr '[:upper:]' '[:lower:]' <<<"$1"; }

# name<TAB>path<TAB>url, one per submodule.
entries() {
  [ -f "$file" ] || return 0
  git config --file "$file" --get-regexp '^submodule\..*\.path$' | while read -r key path; do
    name=${key#submodule.}; name=${name%.path}
    url=$(git config --file "$file" --get "submodule.$name.url" || true)
    printf '%s\t%s\t%s\n' "$name" "$path" "$url"
  done
}

case "$cmd" in
  list)
    entries | while IFS=$'\t' read -r _ path url; do printf '%s\t%s\n' "$path" "$(resolve "$url" "$self")"; done ;;
  path-of | uses | uses-lib)
    [ -n "$arg" ] || { echo "kskill-gitmodules.sh: $cmd needs owner/name" >&2; exit 64; }
    want=$(lower "$arg"); own=$(lower "${self%%/*}")/$(lower "${arg#*/}")
    while IFS=$'\t' read -r _ path url; do
      repo=$(lower "$(resolve "$url" "$self")")
      [ -n "$repo" ] || continue
      if [ "$repo" = "$want" ] || { [ "$cmd" = uses-lib ] && [ -n "$self" ] && [ "$repo" = "$own" ]; }; then
        [ "$cmd" = path-of ] && echo "$path"
        exit 0
      fi
    done < <(entries)
    exit 1 ;;
  repo-of)
    [ -n "$arg" ] || { echo "kskill-gitmodules.sh: repo-of needs a path" >&2; exit 64; }
    while IFS=$'\t' read -r _ path url; do
      if [ "$path" = "$arg" ]; then
        repo=$(resolve "$url" "$self"); [ -n "$repo" ] || exit 1
        echo "$repo"; exit 0
      fi
    done < <(entries)
    exit 1 ;;
  pin)
    while IFS=$'\t' read -r name _ url; do
      case "$url" in ./* | ../*) ;; *) continue ;; esac
      repo=$(resolve "$url" "$self")
      [ -n "$repo" ] || { echo "::error::Submodule $name: cannot resolve $url against '${self:-no repository}'." >&2; exit 1; }
      git config "submodule.$name.url" "${KSKILL_GIT_BASE:-https://github.com/}$repo.git"
      echo "Submodule $name: $url is $repo."
    done < <(entries) ;;
  *) echo "usage: kskill-gitmodules.sh [--file F] [--self owner/name] list|path-of|repo-of|uses|uses-lib|pin [arg]" >&2; exit 64 ;;
esac
