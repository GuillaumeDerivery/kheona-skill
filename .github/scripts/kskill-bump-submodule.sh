# This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL was
# not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.
# shellcheck shell=bash
# Moves the submodule that holds a library (a Flutter or Dart SDK consumed as a `path:` dependency) to the commit of one
# of its release tags. Run by the inbox's bump-lib-flutter job (kskill-inbox.yml) on the library's release notice, from
# the repository root, after the checkout.
#   - The submodule is the one whose URL (.gitmodules, SSH or HTTPS) names LIB_REPO, wherever it is checked out.
#   - TAG is a release tag: vX.Y.Z, or <component>-vX.Y.Z (a multi-package library releases one component per tag;
#     the submodule holds the whole repository, so it moves to that tag's commit whichever component it is).
#   - Every submodule is cloned over HTTPS with SUBMODULE_TOKEN (the broker's shared read-only token), given to git
#     through this process's GIT_CONFIG_* only, as kskill-checkout-submodules.sh does: no file holds it.
# Writes path=, tag=, from= (the release of the same component at the old commit, else "unknown"), same_major=
# (true only when from is a known release of the same component and major) and current= (already there) to
# $GITHUB_OUTPUT. Never commits: the job does, after its checks.
# Env: SUBMODULE_TOKEN, LIB_REPO (owner/name), TAG.
set -euo pipefail

: "${LIB_REPO:?LIB_REPO, the library repository, is not set}" "${TAG:?TAG, the release tag, is not set}"
out=${GITHUB_OUTPUT:-/dev/null}
summary=${GITHUB_STEP_SUMMARY:-/dev/null}
[[ "$LIB_REPO" =~ ^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$ ]] || { echo "::error::Not a repository: '$LIB_REPO'." >&2; exit 1; }
[[ "$TAG" =~ ^([A-Za-z0-9._-]+-)?v[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "::error::Unexpected release tag [$TAG]: vX.Y.Z or <component>-vX.Y.Z." >&2; exit 1; }
[ -f .gitmodules ] || { echo "::error::No .gitmodules: this job moves the submodule of $LIB_REPO." >&2; exit 1; }

# 1. The submodule of LIB_REPO, by its URL.
want=$(tr '[:upper:]' '[:lower:]' <<<"$LIB_REPO")
path=""
while read -r key url; do
  repo=$(sed -E 's#^(git@github\.com:|ssh://git@github\.com/|https://github\.com/)##; s#\.git$##; s#/$##' <<<"$url" | tr '[:upper:]' '[:lower:]')
  if [ "$repo" = "$want" ]; then
    name=${key#submodule.}; name=${name%.url}
    path=$(git config --file .gitmodules --get "submodule.$name.path"); break
  fi
done < <(git config --file .gitmodules --get-regexp '^submodule\..*\.url$')
[ -n "$path" ] || { echo "::error::No submodule of $LIB_REPO in .gitmodules: nothing to move." >&2; exit 1; }

# 2. Every submodule, over HTTPS with the token (KSKILL_GIT_BASE: a test's local stand-in for GitHub).
base=${KSKILL_GIT_BASE:-https://x-access-token:${SUBMODULE_TOKEN:?SUBMODULE_TOKEN is not set}@github.com/}
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_COUNT=2
export GIT_CONFIG_KEY_0="url.${base}.insteadOf" GIT_CONFIG_VALUE_0="git@github.com:"
export GIT_CONFIG_KEY_1="url.${base}.insteadOf" GIT_CONFIG_VALUE_1="https://github.com/"
if [[ "$base" == file://* ]]; then export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_2=protocol.file.allow GIT_CONFIG_VALUE_2=always; fi
git submodule sync --recursive > /dev/null
git submodule update --init --recursive
git -C "$path" fetch --quiet --tags origin

# 3. Where it is, where it goes.
target=$(git -C "$path" rev-parse --verify --quiet "refs/tags/$TAG^{commit}") ||
  { echo "::error::$LIB_REPO has no tag $TAG." >&2; exit 1; }
prefix=${TAG%v*}
from=$(git -C "$path" tag --points-at HEAD | grep -E "^${prefix//./\\.}v[0-9]+\.[0-9]+\.[0-9]+$" | sort -V | tail -n 1 || true)
from=${from:-unknown}
major() { local v=${1#"$prefix"}; echo "${v%%.*}"; }
same_major=false
[ "$from" = unknown ] || [ "$(major "$from")" != "$(major "$TAG")" ] || same_major=true
{ echo "path=$path"; echo "tag=$TAG"; echo "from=$from"; echo "same_major=$same_major"; } >> "$out"
if [ "$(git -C "$path" rev-parse HEAD)" = "$target" ]; then
  echo "$path is already at $TAG." | tee -a "$summary"
  echo "current=true" >> "$out"; exit 0
fi
git -C "$path" checkout --quiet --detach "$target"
echo "current=false" >> "$out"
echo "Moving $path ($LIB_REPO) from $from to $TAG." | tee -a "$summary"
