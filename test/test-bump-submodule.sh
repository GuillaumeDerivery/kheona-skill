#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL was
# not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.
# .github/scripts/kskill-bump-submodule.sh, offline: a library with component tags as a local bare repository standing
# in for GitHub (KSKILL_GIT_BASE), consumed as a submodule by its SSH URL. The submodule moves to the released tag's
# commit, found by its URL; nothing is committed; the token lands in no file. Also the inbox and release-please wiring.
set -uo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd); S="$HERE/.github/scripts/kskill-bump-submodule.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
pass=0 failed=0
check() { if [[ $2 =~ $3 ]]; then pass=$((pass+1)); echo "ok   $1"; else failed=$((failed+1)); echo "FAIL $1 (got: $2)"; fi; }
export GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
G="git -c protocol.file.allow=always"

# The library: owner "org", repository "sdk", two components released from one repository.
mkdir -p "$T/gh/org"; git init -q --bare -b main "$T/gh/org/sdk.git"
git clone -q "$T/gh/org/sdk.git" "$T/lib" 2>/dev/null
lc() { (cd "$T/lib" && echo "$1" >> f && git add f && git commit -qm "$1" && git rev-parse HEAD); }
c1=$(lc one); (cd "$T/lib" && git tag client-v1.0.0 && git tag core-v2.0.0)
c2=$(lc two); (cd "$T/lib" && git tag client-v1.1.0)
c3=$(lc three); (cd "$T/lib" && git tag -a client-v2.0.0 -m 'client 2.0.0' && git tag core-v2.1.0)
(cd "$T/lib" && git push -q origin main --tags)

# The app: the library as a submodule at packages/sdk, by its SSH URL, at client-v1.0.0.
app() {
  rm -rf "$T/app"; mkdir -p "$T/app"; git -C "$T/app" init -q
  $G -C "$T/app" submodule add -q "$T/gh/org/sdk.git" packages/sdk 2>/dev/null
  git -C "$T/app/packages/sdk" checkout -q "$c1"
  git -C "$T/app" config --file .gitmodules submodule.packages/sdk.url "${URL:-git@github.com:org/sdk.git}"
  git -C "$T/app" add -A; git -C "$T/app" commit -qm app
  rm -rf "$T/app/packages/sdk" "$T/app/.git/modules"; git -C "$T/app" config --remove-section submodule.packages/sdk 2>/dev/null || true
}
run() { : > "$T/out"; (cd "$T/app" && env GITHUB_REPOSITORY="${SELF:-org/app}" LIB_REPO="${LIB:-org/sdk}" TAG="$1" SUBMODULE_TOKEN=ghs_secret0123 KSKILL_GIT_BASE="file://$T/gh/" \
  GITHUB_OUTPUT="$T/out" GITHUB_STEP_SUMMARY=/dev/null bash "$S" 2>&1); }

app; out=$(run client-v1.1.0); rc=$?
check "exit 0"                                       "$rc:$out" '^0:'
check "the submodule, found by its SSH URL"          "$(grep '^path=' "$T/out")" '^path=packages/sdk$'
check "moved to the tag's commit"                    "$(git -C "$T/app/packages/sdk" rev-parse HEAD)" "^$c2$"
check "from: the same component's release"          "$(grep '^from=' "$T/out")" '^from=client-v1.0.0$'
check "same major"                                   "$(grep '^same_major=' "$T/out")" '^same_major=true$'
check "the superproject sees the move, uncommitted"  "$(git -C "$T/app" status --porcelain)" '^ M packages/sdk$'
check ".gitmodules untouched"                        "$(git -C "$T/app" diff --name-only -- .gitmodules)" '^$'
check "the token is in no file"                      "$(grep -rl ghs_secret0123 "$T/app" 2>/dev/null | wc -l | tr -d ' ')" '^0$'

app; run client-v2.0.0 > /dev/null
check "an annotated tag: its commit"                 "$(git -C "$T/app/packages/sdk" rev-parse HEAD)" "^$c3$"
check "a new major: not same_major"                  "$(grep '^same_major=' "$T/out")" '^same_major=false$'
app; run core-v2.1.0 > /dev/null
check "another component's tag: that commit (the submodule holds the whole repository)" "$(git -C "$T/app/packages/sdk" rev-parse HEAD)" "^$c3$"
check "... from: that component's release at the old commit" "$(grep '^from=' "$T/out")" '^from=core-v2.0.0$'
app; run client-v1.0.0 > /dev/null
check "already there: current=true, nothing moved"   "$(grep '^current=' "$T/out"):$(git -C "$T/app" status --porcelain)" '^current=true:$'
app; LIB=Org/SDK run client-v1.1.0 > /dev/null
check "the repository matched whatever its case"     "$(grep '^path=' "$T/out")" '^path=packages/sdk$'
app; out=$(run 'client-v1.1'); check "a tag that is not a release: refused" "$?:$out" '^1:.*Unexpected release tag'
app; out=$(run client-v9.9.9); check "a tag the library lacks: refused"     "$?:$out" '^1:.*no tag client-v9\.9\.9'
app; out=$(LIB=org/other run client-v1.1.0); check "no submodule of that repository: refused" "$?:$out" '^1:.*No submodule of org/other'

# A relative URL (../sdk.git), resolved against the repository's own owner/name: the same .gitmodules reaches the
# library of whichever organisation holds the repository. "orgb" holds a fork whose client-v1.1.0 is its own commit.
mkdir -p "$T/gh/orgb"; git clone -q --bare "$T/gh/org/sdk.git" "$T/gh/orgb/sdk.git" 2>/dev/null
git clone -q "$T/gh/orgb/sdk.git" "$T/libb" 2>/dev/null
cb=$(cd "$T/libb" && git checkout -q main && echo b >> f && git add f && git commit -qm b && git rev-parse HEAD)
(cd "$T/libb" && git tag -f client-v1.1.0 >/dev/null && git push -q origin main && git push -q -f origin client-v1.1.0)
URL=../sdk.git app; LIB=org/sdk run client-v1.1.0 > /dev/null
check "relative ../sdk.git in org/app: org/sdk, found and moved" "$(grep '^path=' "$T/out"):$(git -C "$T/app/packages/sdk" rev-parse HEAD)" "^path=packages/sdk:$c2$"
check "... .gitmodules keeps the relative URL"       "$(git -C "$T/app" config --file .gitmodules submodule.packages/sdk.url)" '^\.\./sdk\.git$'
URL=../sdk app; out=$(SELF=orgb/app LIB=orgb/sdk run client-v1.1.0); rc=$?
check "relative ../sdk in orgb/app: its own organisation's fork" "$rc:$(git -C "$T/app/packages/sdk" rev-parse HEAD)" "^0:$cb$"
URL=../sdk.git app; out=$(SELF=orgb/app LIB=org/sdk run client-v1.1.0)
check "... and never the parent's: no submodule of org/sdk there" "$?:$out" '^1:.*No submodule of org/sdk'
URL=../../org/sdk.git app; LIB=org/sdk SELF=orgb/app run client-v1.1.0 > /dev/null
check "relative ../../org/sdk.git: that owner's repository" "$(git -C "$T/app/packages/sdk" rev-parse HEAD)" "^$c2$"

# Wiring: the inbox's Flutter bump job runs it and the CI's checks; release-please notifies with every released tag.
W=$HERE/.github/workflows
job=$(awk '/^  bump-lib-flutter:$/ { f = 1; print; next } f && /^  [a-z-]+:$/ { exit } f' "$W/kskill-inbox.yml")
check "inbox: a Flutter bump job"                    "$job" 'kskill-bump-submodule\.sh'
plan=$(awk '/^  bump-lib-plan:$/ { f = 1; print; next } f && /^  [a-z-]+:$/ { exit } f' "$W/kskill-inbox.yml")
check "... after the plan, started by the library's release notice" "$job:$plan" "needs: bump-lib-plan.*github.event.action == 'lib-released'"
check "... for a Flutter repository only"            "$job" "needs.bump-lib-plan.outputs.stack == 'flutter'"
check "... never in a fork"                          "$job" '!github.event.repository.fork'
check "... analyze and test before the PR"           "$job" 'flutter analyze.*flutter test|flutter test'
check "the Node bump job skips a Flutter repository" "$(awk '/^  bump-lib:$/ { f = 1; next } f && /^  [a-z-]+:$/ { exit } f' "$W/kskill-inbox.yml" | grep -c "needs.bump-lib-plan.outputs.stack != 'flutter'")" '^1$'
rp=$(cat "$W/kskill-release-please.yml")
check "release-please: every released tag, a component's included" "$rp" "paths_released"
check "... the notice names the released repository" "$rp" 'LIBRARY="\$GITHUB_REPOSITORY" bash "\$KSKILL_HOME/\.github/scripts/kskill-notify-release\.sh"'
check "... the script sends it as the payload"       "$(cat "$HERE/.github/scripts/kskill-notify-release.sh")" 'client_payload\[repository\]=\$LIBRARY'

echo "$pass passed, $failed failed"
[ "$failed" -eq 0 ]
