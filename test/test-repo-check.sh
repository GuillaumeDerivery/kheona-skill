#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL was
# not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.
# The repository check: callers, Renovate preset, undeclared workflows, the local rules.
set -uo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd); K="$HERE/scripts/kskill-repo-check.sh"; C="$HERE/scripts/kskill-callers.mjs"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
pass=0 failed=0
check() { if [[ $2 =~ $3 ]]; then pass=$((pass+1)); echo "ok   $1"; else failed=$((failed+1)); echo "FAIL $1 (got: $2)"; fi; }
R=$T/r; mkdir -p "$R"; git -C "$R" init -q; cd "$R" || exit 1
echo '{}' > package.json; echo '{"role":"library"}' > .kheona.json
printf '.env\n.env.*\n!.env.example\n' > .gitignore
echo '{"extends":["github>owner/kheona-skill//renovate/default"]}' > renovate.json
node "$C" write --repo . --self owner/kheona-skill --sha 0123456789abcdef0123456789abcdef01234567 --version v1.0.0 > /dev/null
git add -A
out=$(bash "$K" --json . "$HERE"); rc=$?
check "complete: ok" "$rc $(jq -c '[.ok, .kheonaJson]' <<<"$out")" '^0 \[true,"valid"\]$'
rm renovate.json; git add -A
out=$(bash "$K" --json . "$HERE"); rc=$?
check "no renovate.json fails" "$rc $(jq -r '.errors[0].file' <<<"$out")" '^1 renovate.json$'
# A static site: no stack (no package.json), role project. Renovate skips a repository without renovate.json, so the
# preset is required there too.
S=$T/site; mkdir -p "$S"; git -C "$S" init -q
(cd "$S" && echo '{"role":"project"}' > .kheona.json && printf '.env\n.env.*\n!.env.example\n' > .gitignore && echo '<p>' > index.html &&
  node "$C" write --repo . --self owner/kheona-skill --sha 0123456789abcdef0123456789abcdef01234567 --version v1.0.0 > /dev/null && git add -A)
out=$(cd "$S" && bash "$K" --json . "$HERE"); rc=$?
check "a static site with no renovate.json fails" "$rc $(jq -r '[.errors[].file]|join(",")' <<<"$out")" '^1 .*renovate\.json'
(cd "$S" && echo '{"extends":["github>owner/kheona-skill//renovate/default#v1.0.0"]}' > renovate.json && git add -A)
out=$(cd "$S" && bash "$K" --json . "$HERE"); rc=$?
check "... with it, it passes" "$rc" '^0$'
echo '{"extends":["github>owner/kheona-skill//renovate/default"]}' > renovate.json; rm .github/workflows/kskill-pr.yml; git add -A
out=$(bash "$K" --json . "$HERE"); rc=$?
check "a missing caller fails" "$rc $(jq -c '.callers[0].path' <<<"$out")" 'kskill-pr.yml'
node "$C" write --repo . --self owner/kheona-skill --sha 0123456789abcdef0123456789abcdef01234567 --version v1.0.0 > /dev/null
echo 'on: push' > .github/workflows/mine.yml; git add -A
out=$(bash "$K" --json . "$HERE"); rc=$?
check "an undeclared workflow fails" "$rc $(jq -c .undeclared <<<"$out")" '^1 .*mine.yml'
echo '{"role":"library","workflows":{"local":{"mine.yml":"our own"}}}' > .kheona.json; git add -A
out=$(bash "$K" --json . "$HERE"); rc=$?
check "... declared, it passes" "$rc" '^0$'
echo 'mongodb://user:pw@db1.corp/x' > config.json; git add -A
out=$(bash "$K" --json . "$HERE"); check "a committed MongoDB URI is listed" "$(jq -r '.mongo[0].path' <<<"$out")" 'config.json'
# 10. delivery: a Flutter app whose callers deliver.
rm -f config.json
mkdir -p .github/workflows; printf 'on: push\n' > .github/workflows/kskill-deliver.yml
echo '{"role":"library","workflows":{"local":{"mine.yml":"our own","kskill-deliver.yml":"t"},"cd":{"ios":{"lane":"store"}}}}' > .kheona.json; git add -A
out=$(bash "$K" --json . "$HERE"); rc=$?
check "delivery: no Fastfile, no Appfile: fails" "$rc $(jq -c '[.delivery[] | .path + " " + .problem]' <<<"$out")" '^1 \["android/fastlane/Fastfile missing","android/fastlane/Appfile missing","ios/fastlane/Fastfile missing","ios/fastlane/Appfile missing"\]$'
mkdir -p android/fastlane ios/fastlane; touch android/fastlane/Appfile ios/fastlane/Appfile
printf 'platform :android do\n  lane :beta do\n  end\nend\n' > android/fastlane/Fastfile
printf 'platform :ios do\n  lane :beta do\n  end\nend\n' > ios/fastlane/Fastfile; git add -A
out=$(bash "$K" --json . "$HERE"); rc=$?
check "... the iOS Fastfile lacks the lane .kheona.json names" "$rc $(jq -c '[.delivery[] | .path + " " + .lane + " " + .problem]' <<<"$out")" '^1 \["ios/fastlane/Fastfile store no lane"\]$'
printf 'platform :ios do\n  lane :store do\n  end\nend\n' > ios/fastlane/Fastfile; git add -A
out=$(bash "$K" --json . "$HERE"); check "... every lane defined: no delivery finding" "$(jq -c .delivery <<<"$out")" '^\[\]$'
echo '{"role":"library","workflows":{"local":{"mine.yml":"our own","kskill-deliver.yml":"t"},"cd":{"enabled":false}}}' > .kheona.json; rm -rf android ios; git add -A
out=$(bash "$K" --json . "$HERE"); check "... workflows.cd.enabled false: nothing checked" "$(jq -c .delivery <<<"$out")" '^\[\]$'
# Renovate's Flutter: renovate.json constraints.flutter equals the .fvmrc pin.
F=$T/f; mkdir -p "$F"; git -C "$F" init -q; cd "$F" || exit 1
printf 'name: x\nenvironment:\n  sdk: ^3.0.0\n' > pubspec.yaml; echo '{"flutter":"3.47.9"}' > .fvmrc
echo '{"extends":["github>owner/kheona-skill//renovate/default"]}' > renovate.json; git add -A
fl() { bash "$K" --json . "$HERE" | jq -r '[.errors[] | select(.file == "renovate.json") | .message] | join(";")'; }
check "flutter: no constraints.flutter fails" "$(fl)" 'constraints.flutter must be the pinned Flutter, 3\.47\.9 \(found: none\)'
echo '{"extends":["github>owner/kheona-skill//renovate/default"],"constraints":{"flutter":"3.47.8"}}' > renovate.json; git add -A
check "... another version fails" "$(fl)" 'found: 3\.47\.8'
echo '{"extends":["github>owner/kheona-skill//renovate/default"],"constraints":{"flutter":"3.47.9"}}' > renovate.json; git add -A
check "... the pinned version passes" "$(fl)" '^$'
echo "$pass passed, $failed failed"; [ "$failed" = 0 ]
