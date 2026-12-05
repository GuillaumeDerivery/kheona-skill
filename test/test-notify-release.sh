#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL was
# not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.
# .github/scripts/kskill-notify-release.sh against a fake gh: a library's release notice goes to the repositories of its
# own owner only (any URL form, a relative one resolved against the consumer), one notice per tag, naming the library;
# never to another owner's repository, even one whose .gitmodules names the library. The same script serves the parent
# and a library fork.
set -uo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd); S="$HERE/.github/scripts/kskill-notify-release.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
pass=0 failed=0
check() { if [[ $2 =~ $3 ]]; then pass=$((pass+1)); echo "ok   $1"; else failed=$((failed+1)); echo "FAIL $1 (got: $2)"; fi; }

mkdir -p "$T/bin" "$T/gm"
# gh api repos/<o>/<r>/contents/.gitmodules --jq .content -> base64 of $T/gm/<o>_<r>; dispatches -> logged.
cat > "$T/bin/gh" <<'GH'
#!/usr/bin/env bash
path=$2
case "$path" in
  repos/*/contents/.gitmodules)
    r=${path#repos/}; r=${r%/contents/.gitmodules}; f="$GM/${r/\//_}"
    [ -f "$f" ] || exit 1; base64 < "$f" ;;
  repos/*/dispatches)
    r=${path#repos/}; r=${r%/dispatches}
    [ "$r" != "$FAIL_REPO" ] || exit 1
    echo "dispatch $r $*" >> "$LOG" ;;
  *) exit 1 ;;
esac
GH
chmod +x "$T/bin/gh"
gm() { printf '[submodule "lib"]\n\tpath = submodules/lib\n\turl = %s\n' "$2" > "$T/gm/$1"; }
gm acme_abs git@github.com:acme/lib.git
gm acme_rel ../lib.git
gm acme_other ../tool.git
gm acme_flutter https://github.com/ACME/lib
gm other_abs git@github.com:acme/lib.git          # another owner naming the parent directly: never notified
gm other_rel ../lib.git                           # another owner's consumer: its own fork, never the parent
gm fork-org_app ../lib.git
cat > "$T/listing.json" <<'JSON'
[
 {"full_name":"acme/abs","fork":false,"archived":false,"topics":["klib"]},
 {"full_name":"acme/rel","fork":false,"archived":false,"topics":["klib"]},
 {"full_name":"acme/other","fork":false,"archived":false,"topics":["klib"]},
 {"full_name":"acme/flutter","fork":false,"archived":false,"topics":["klib"]},
 {"full_name":"acme/notopic","fork":false,"archived":false,"topics":[]},
 {"full_name":"acme/afork","fork":true,"archived":false,"topics":["klib"]},
 {"full_name":"other/abs","fork":false,"archived":false,"topics":["klib"]},
 {"full_name":"other/rel","fork":false,"archived":false,"topics":["klib"]},
 {"full_name":"fork-org/app","fork":false,"archived":false,"topics":["klib"]},
 {"full_name":"fork-org/lib","fork":true,"archived":false,"topics":["klib"]}
]
JSON
echo '{"acme":"t1","other":"t2","fork-org":"t3"}' > "$T/tokens.json"
run() { : > "$T/log"; env PATH="$T/bin:$PATH" GM="$T/gm" LOG="$T/log" FAIL_REPO="${FAIL_REPO:-}" KSKILL_REPOS_FROM="$T/listing.json" \
  KSKILL_APP_TOKENS="$T/tokens.json" TOPIC=klib EVENT=lib-released GITHUB_STEP_SUMMARY=/dev/null "$@" bash "$S" 2>&1; }

out=$(run LIBRARY=acme/lib TAGS=$'client-v1.2.0\ncore-v2.0.0'); rc=$?
log=$(cat "$T/log")
check "the parent: exit 0"                               "$rc" '^0$'
check "same owner, SSH URL: notified"                    "$log" 'dispatch acme/abs .*client_payload\[tag\]=client-v1\.2\.0'
check "same owner, relative ../lib.git: notified"        "$log" 'dispatch acme/rel '
check "same owner, HTTPS in another case: notified"      "$log" 'dispatch acme/flutter '
check "one notice per tag"                               "$(grep -c '^dispatch acme/rel ' <<<"$log")" '^2$'
check "the notice names the library"                     "$(grep '^dispatch acme/rel ' <<<"$log" | head -1)" 'client_payload\[repository\]=acme/lib'
check "the event"                                        "$log" 'event_type=lib-released'
check "another submodule: not notified, said so"         "$(grep -c 'acme/other' <<<"$log"):$out" '^0:.*acme/other carries the topic klib but has no acme/lib submodule'
check "another owner naming the parent: never notified"  "$(grep -c '^dispatch other/' <<<"$log")" '^0$'
check "another organisation's consumer: never notified"  "$(grep -c '^dispatch fork-org/' <<<"$log")" '^0$'
check "a fork: never notified (its sync brings it)"      "$(grep -c '^dispatch acme/afork' <<<"$log")" '^0$'
check "no topic: not notified"                           "$(grep -c '^dispatch acme/notopic' <<<"$log")" '^0$'

out=$(run LIBRARY=fork-org/lib TAGS=v1.0.0); rc=$?
log=$(cat "$T/log")
check "a library fork: its organisation's consumer, by ../lib.git" "$rc:$log" '^0:dispatch fork-org/app .*client_payload\[repository\]=fork-org/lib'
check "... and nobody else"                              "$(wc -l < "$T/log" | tr -d ' ')" '^1$'

echo '{"acme":"t1"}' > "$T/tokens-acme.json"
out=$(run LIBRARY=fork-org/lib TAGS=v1.0.0 KSKILL_APP_TOKENS="$T/tokens-acme.json"); rc=$?
check "no token for its own owner: exit 1, said so"      "$rc:$out" '^1:.*No token for fork-org'
out=$(FAIL_REPO=acme/rel run LIBRARY=acme/lib TAGS=v1.0.0); rc=$?
check "a notice that fails: exit 1, the others sent"     "$rc:$(grep -c '^dispatch' "$T/log")" '^1:2$'
out=$(run LIBRARY=acme/lib TAGS=''); rc=$?
check "no tag: nobody notified, exit 0"                  "$rc:$(wc -l < "$T/log" | tr -d ' ')" '^0:0$'

echo "notify-release: $pass passed, $failed failed"
[ "$failed" = 0 ]
