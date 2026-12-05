# This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL was
# not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.
# shellcheck shell=bash
# Lets `pub get` fetch a Flutter or Dart package's private git dependencies of the repository's own owner
# (`dependencies: x: git: {url: git@github.com:<owner>/<repo>.git}`, or https): CI has no SSH key, so without this the
# fetch fails with "Permission denied (publickey)". Run before every `pub get` (the Flutter CI, the packages' CI, the
# store delivery, the web image's build).
#
#   bash kskill-pub-git-auth.sh setup [dir...]                     for the rest of the job ($GITHUB_ENV)
#   bash kskill-pub-git-auth.sh setup --gitconfig FILE [dir...]    a git config file instead, for a Docker build's
#                                                                  BuildKit secret (never a build argument)
# 1. Looks for a git URL of the owner (github.com/<owner>/, SSH or HTTPS) in every pubspec.yaml and pubspec.lock under
#    the dirs (default: .). None: nothing to do (needed=false), no token asked for.
# 2. Asks the token broker for its shared read-only token (kskill-token.sh, `shared`): the broker's policy must list
#    each dependency under `shared.<owner>` and the App must be installed on it (contents: read). Refused: a warning,
#    not a failure (a public dependency needs no token; a private one then fails at `pub get`, which names it).
#    PUB_GIT_TOKEN, when already set, is used instead of asking.
# 3. Rewrites the owner's URLs to HTTPS with the token, through git's url.<base>.insteadOf (SSH, ssh:// and HTTPS
#    forms): as GIT_CONFIG_COUNT/KEY/VALUE lines in $GITHUB_ENV (the job's later steps; the runner's own file, outside
#    the working tree), or in FILE. Nothing is written to the working tree, the pubspec files or the git config of the
#    checkout: `pub` records the URL as written, and the pub cache keeps it without the token. The token is masked.
# Env: GITHUB_REPOSITORY_OWNER (or KSKILL_GIT_OWNER), KSKILL_TOKEN_BROKER_URL, GITHUB_ENV, GITHUB_OUTPUT (needed=,
# and gitconfig=FILE when written).
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
mode=${1:-}; shift || true
[ "$mode" = setup ] || { echo "usage: kskill-pub-git-auth.sh setup [--gitconfig FILE] [dir...]" >&2; exit 64; }
file=""
if [ "${1:-}" = --gitconfig ]; then file=${2:?--gitconfig needs a file}; shift 2; fi
[ $# -gt 0 ] || set -- .
owner=${KSKILL_GIT_OWNER:-${GITHUB_REPOSITORY_OWNER:?GITHUB_REPOSITORY_OWNER is not set}}
[[ "$owner" =~ ^[A-Za-z0-9-]+$ ]] || { echo "::error::Not a GitHub owner: '$owner'." >&2; exit 64; }
out=${GITHUB_OUTPUT:-/dev/null}

# 1. Every spelling of the owner the files use (insteadOf matches a prefix exactly, case included).
spellings=$(find "$@" \( -name .dart_tool -o -name build -o -name .git -o -name node_modules -o -name .pub-cache \) -prune \
  -o \( -name pubspec.yaml -o -name pubspec.lock \) -type f -print0 2>/dev/null |
  xargs -0 -r grep -hoiE "(git@github\.com:|ssh://git@github\.com/|https://github\.com/)$owner/" 2>/dev/null |
  sed -E 's#^(git@github\.com:|ssh://git@github\.com/|https://github\.com/)##; s#/$##' | grep -E '^[A-Za-z0-9-]+$' | sort -u || true)
if [ -z "$spellings" ]; then
  echo "No git dependency of $owner in the pubspec files: no token needed."
  echo "needed=false" >> "$out"; exit 0
fi
echo "needed=true" >> "$out"
echo "The pubspec files name git repositories of $owner: fetching them with the token broker's shared read-only token."

# 2. The token.
token=${PUB_GIT_TOKEN:-}
if [ -z "$token" ]; then
  minted=$(mktemp "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/kskill-token.XXXXXX")
  if GITHUB_OUTPUT=$minted KSKILL_TOKEN_SHARED=true KSKILL_TOKEN_PERMISSIONS='{"contents": "read"}' KSKILL_TOKEN_REPOSITORY='' \
      bash "$HERE/kskill-token.sh"; then
    token=$(sed -n 's/^token=//p' "$minted")
  fi
  rm -f "$minted"
fi
if [ -z "$token" ]; then
  echo "::warning::No token for $owner's git dependencies: a private one fails at pub get (\"Permission denied (publickey)\" or \"could not read Username\"). The token broker's policy must list it under shared.$owner, and the App must be installed on it with contents: read."
  exit 0
fi
echo "::add-mask::$token"

# 3. The rewrite: the owner's SSH, ssh:// and HTTPS URLs, for each spelling, to HTTPS with the token.
rules=()
while IFS= read -r o; do
  for from in "git@github.com:$o/" "ssh://git@github.com/$o/" "https://github.com/$o/"; do
    rules+=("url.https://x-access-token:${token}@github.com/$o/.insteadOf" "$from")
  done
done <<<"$spellings"

if [ -n "$file" ]; then
  install -m 600 /dev/null "$file"   # readable by this runner's user alone, from its first byte
  for ((i = 0; i < ${#rules[@]}; i += 2)); do git config --file "$file" --add "${rules[i]}" "${rules[i+1]}"; done
  echo "gitconfig=$file" >> "$out"
  echo "Wrote the rewrite to $file ($(( ${#rules[@]} / 2 )) rules): mount it as a BuildKit secret, delete it after the build."
  exit 0
fi

: "${GITHUB_ENV:?GITHUB_ENV is not set}"
# After any GIT_CONFIG_* this job already exported (git reads KEY_0..KEY_<COUNT-1>).
n=${GIT_CONFIG_COUNT:-0}
[[ "$n" =~ ^[0-9]+$ ]] || n=0
{
  for ((i = 0; i < ${#rules[@]}; i += 2)); do
    echo "GIT_CONFIG_KEY_$n=${rules[i]}"
    echo "GIT_CONFIG_VALUE_$n=${rules[i+1]}"
    n=$((n + 1))
  done
  echo "GIT_CONFIG_COUNT=$n"
} >> "$GITHUB_ENV"
echo "git rewrites $owner's GitHub URLs to HTTPS with the token for the rest of this job ($(( ${#rules[@]} / 2 )) rules)."
