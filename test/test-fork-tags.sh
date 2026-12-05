#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL was
# not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.
# .github/scripts/kskill-fork-tags.sh, offline: a parent and a library fork as local bare repositories. A missing
# release tag on the fork's branch is pushed; one whose commit the fork lacks waits; an existing one is untouched; a
# conflicting one is reported and fails the run, never moved; a tag that is not a release is not copied. Also the
# wiring: the fork side of kskill-sync-upstream.yml and the inbox run .github/actions/kskill-fork-release, which
# notifies this owner's repositories only.
set -uo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd); S="$HERE/.github/scripts/kskill-fork-tags.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
pass=0 failed=0
check() { if [[ $2 =~ $3 ]]; then pass=$((pass+1)); echo "ok   $1"; else failed=$((failed+1)); echo "FAIL $1 (got: $2)"; fi; }
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

git init -q --bare -b main "$T/parent.git"
git clone -q "$T/parent.git" "$T/seed" 2>/dev/null
c() { (cd "$T/seed" && echo "$1" >> f && git add f && git commit -qm "$1" && git rev-parse HEAD); }
c1=$(c one); c2=$(c two)
(cd "$T/seed" && git tag v1.0.0 "$c1" && git tag -a v1.1.0 -m 'release 1.1.0' "$c2" && git tag client-v0.2.0 "$c2" \
  && git tag v0.9.0 "$c1" && git tag v0.8.0 "$c1" && git push -q origin main --tags)
# The fork: a copy of the parent's main at c2, without tags; one same tag, one tag at another commit.
git clone -q --bare --no-tags "$T/parent.git" "$T/fork.git"
git -C "$T/fork.git" for-each-ref --format='delete %(refname)' refs/tags | git -C "$T/fork.git" update-ref --stdin
git -C "$T/fork.git" tag v0.9.0 "$c1"          # same as the parent's
git -C "$T/fork.git" tag v0.8.0 "$c2"          # differs from the parent's
# A parent commit the fork does not have yet (a sync PR still open), tagged.
c3=$(c three); (cd "$T/seed" && git tag v1.2.0 "$c3" && git push -q origin main --tags)

git clone -q "$T/fork.git" "$T/work" 2>/dev/null
git -C "$T/work" remote add parent-remote "$T/parent.git"
run() { (cd "$T/work" && UPSTREAM=parent-remote BASE=main GITHUB_OUTPUT="$T/out" GITHUB_STEP_SUMMARY="$T/summary" bash "$S" 2>&1); }
: > "$T/out"; out=$(run); rc=$?
tags() { git -C "$T/fork.git" for-each-ref --format='%(refname:strip=2) %(objecttype) %(*objectname)%(objectname)' refs/tags | sort; }
fork=$(tags)
check "a conflict: exit 1, after the rest"               "$rc" '^1$'
check "a missing tag on the fork's branch: pushed"       "$(grep '^v1.0.0 ' <<<"$fork")" "^v1.0.0 commit $c1$"
check "... an annotated one stays annotated"             "$(grep '^v1.1.0 ' <<<"$fork")" "^v1.1.0 tag $c2"
check "... a component tag too"                          "$(grep -c '^client-v0.2.0 ' <<<"$fork")" '^1$'
check "a tag whose commit the fork lacks: not pushed"    "$(grep -c '^v1.2.0 ' <<<"$fork")" '^0$'
check "... said to wait"                                 "$out" 'wait until their commit is on main.*v1\.2\.0'
check "an existing tag, same commit: untouched"          "$(grep '^v0.9.0 ' <<<"$fork")" "^v0.9.0 commit $c1$"
check "a conflicting tag: never moved"                   "$(grep '^v0.8.0 ' <<<"$fork")" "^v0.8.0 commit $c2$"
check "... reported as an error"                         "$out" '::error::Tag v0\.8\.0 differs from the parent'
check "a tag that is not a release: not copied"          "$(grep -cE '^(nightly|v1\.0) ' <<<"$fork")" '^0$'
check "... and in the summary"                           "$(cat "$T/summary")" 'v0\.8\.0'
check "counts"                                           "$(tr '\n' ' ' < "$T/out")" '^created=(v1\.0\.0|v1\.1\.0|client-v0\.2\.0)( (v1\.0\.0|v1\.1\.0|client-v0\.2\.0)){2} waiting=1 conflicts=1 $'
check "no stray refs left in the clone"                  "$(git -C "$T/work" for-each-ref refs/kskill-mirror | wc -l | tr -d ' ')" '^0$'

# The sync PR merged (the fork's main now has c3): the waiting tag follows; nothing else moves.
git -C "$T/seed" push -q "$T/fork.git" "$c3:refs/heads/main"
: > "$T/out"; out=$(run)
check "after the merge, the waiting tag is pushed"       "$(git -C "$T/fork.git" rev-parse v1.2.0)" "^$c3$"
check "... only it"                                      "$(tr '\n' ' ' < "$T/out")" '^created=v1\.2\.0 waiting=0 conflicts=1 $'
check "... the conflicting tag still untouched"          "$(git -C "$T/fork.git" rev-parse v0.8.0)" "^$c2$"
: > "$T/out"; run > /dev/null
check "a third run pushes nothing"                       "$(tr '\n' ' ' < "$T/out")" '^created= waiting=0 conflicts=1 $'

# Never forced, never deletes: the script carries neither.
check "no --force, no tag deletion in the script"        "$(grep -v '^[[:space:]]*#' "$S" | grep -cE -- '--force|push[^#]*--delete|push[^#]* :refs/tags')" '^0$'

# Wiring.
A="$T/action.code"; grep -v '^[[:space:]]*#' "$HERE/.github/actions/kskill-fork-release/action.yml" > "$A"
check "the action runs it"                               "$(grep -c 'kskill-fork-tags\.sh' "$A")" '^1$'
check "... only in a library fork"                       "$(grep -c 'if \[ "$role" != library \]' "$A")" '^1$'
check "... then notifies, this fork as the library"      "$(grep -B1 'kskill-notify-release' "$A" | tr '\n' ' ')" 'LIBRARY="\$GITHUB_REPOSITORY"'
check "... with this owner's token only (--own)"         "$(grep -c 'kskill-app-tokens.mjs" "\$dir" --own' "$A")" '^1$'
check "... the notice also after a conflict"             "$(grep -c 'kskill-fork-tags.sh" || rc=\$?' "$A")" '^1$'
W="$HERE/.github/workflows/kskill-sync-upstream.yml"
job=$(awk '/^  fork-release:/ { f = 1 } f { print }' "$W")
check "sync-upstream: a fork-side job on the push"       "$job" 'if: \$\{\{ github\.event\.repository\.fork'
check "... the full history"                             "$job" 'fetch-depth: 0'
check "... runs the action"                              "$job" 'uses: \$/\.github/actions/kskill-fork-release'
check "... never cancelled mid-way"                      "$job" 'cancel-in-progress: false'
check "the parent's notice keeps its own job's concurrency" "$(awk '/^  notify:/ { f = 1 } /^  fork-release:/ { f = 0 } f' "$W")" 'group: kskill-sync-upstream-notify'
I="$HERE/.github/workflows/kskill-inbox.yml"
check "inbox: a library fork already in sync runs it"    "$(grep -B2 'uses: \$/\.github/actions/kskill-fork-release' "$I")" "status == 'current'"
R="$HERE/.github/workflows/kskill-release-please.yml"
check "release-please: a library's release notifies its forks" "$(grep -B12 'kskill-notify-forks\.sh' "$R")" "role == 'library'"
check "... with a token per owner minted for it"            "$(grep -B12 'kskill-notify-forks\.sh' "$R")" 'KSKILL_APP_TOKENS="\$RUNNER_TEMP/kskill-owners/tokens\.json"'
check "... and a broker refusal does not fail the release"  "$(grep -A3 'id: owners' "$R")" 'continue-on-error: true'
check "... and its own owner's repositories through the script" "$(grep -v '^[[:space:]]*#' "$R" | grep -c 'kskill-notify-release\.sh')" '^1$'
check "the caller of sync-upstream is unchanged (push to main)" "$(jq -c '."kskill-sync-upstream.yml".events' "$HERE/.github/callers.json")" '^\{"push":\{"branches":\["main"\]\}\}$'

echo "$pass passed, $failed failed"
[ "$failed" -eq 0 ]
