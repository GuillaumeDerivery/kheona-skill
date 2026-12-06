#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL was
# not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.
# Flutter jobs clone the private submodules before any `pub get`, with the action the Node CI's script backs
# (.github/actions/kskill-submodules -> kskill-checkout-submodules.sh), and carry the OIDC identity it needs. The web
# image needs no token: the deploy clones the submodules into the checkout, and the build's context is that checkout.
set -uo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd); W="$HERE/.github/workflows"
pass=0 failed=0
check() { if [[ $2 =~ $3 ]]; then pass=$((pass+1)); echo "ok   $1"; else failed=$((failed+1)); echo "FAIL $1 (got: $2)"; fi; }

# job <file> <job>: the job's lines.
job() { awk -v j="  $2:" '$0 == j { f = 1; next } f && /^  [a-z-]+:$/ { exit } f' "$W/$1"; }
for spec in kskill-ci-flutter.yml:verify kskill-ci-flutter.yml:ios-packages kskill-deliver-flutter.yml:android \
  kskill-deliver-flutter.yml:ios kskill-ci-packages.yml:flutter kskill-inbox.yml:refresh-flutter; do
  f=${spec%%:*}; j=${spec#*:}; body=$(job "$f" "$j")
  check "$f $j: clones the submodules" "$(grep -c 'uses: \$/.github/actions/kskill-submodules' <<<"$body")" '^1$'
  check "$f $j: ... before its first pub get" "$(awk '/kskill-submodules/ { s = NR } /pub get|kskill-flutter-package.sh/ && !p { p = NR } END { print (s && p && s < p) ? "before" : "after:" s ":" p }' <<<"$body")" '^before$'
  check "$f $j: ... with the OIDC identity" "$(grep -c 'id-token: write' <<<"$body")" '^[1-9]'
done
A=$HERE/.github/actions/kskill-submodules/action.yml
check "the action: the broker's shared read-only token" "$(grep -c "KSKILL_TOKEN_SHARED=true KSKILL_TOKEN_PERMISSIONS='{\"contents\": \"read\"}'" "$A")" '^1$'
check "... then the Node CI's script"                   "$(grep -c 'kskill-checkout-submodules.sh' "$A")" '^[1-9]'
check "... nothing without .gitmodules"                 "$(grep -c 'if \[ ! -f .gitmodules \]' "$A")" '^1$'
check "... the token's temporary output removed"        "$(grep -c 'rm -f "\$out"' "$A")" '^[1-9]'

# The web image: the deploy clones the submodules (any stack) before the build, whose context is the checkout.
d=$(job kskill-deploy.yml deploy)
check "deploy: clones the submodules before the build" "$(awk '/kskill-checkout-submodules.sh/ { s = NR } /kskill-deploy-eks/ && !b { b = NR } END { print (s && b && s < b) ? "before" : "no" }' <<<"$d")" '^before$'
check "... the build context is the checkout (submodule files included)" "$(grep -A3 'docker/build-push-action' "$HERE/.github/actions/kskill-deploy-eks/action.yml" | grep -A2 'with:' | grep -c 'context: \.$')" '^1$'
check "... no token passed to the build" "$(grep -ciE 'secret-files|build-secrets|SUBMODULE_TOKEN' "$HERE/.github/actions/kskill-deploy-eks/action.yml")" '^0$'

# A pubspec git: dependency on a private repository is not supported: the docs say so.
check "docs: pub git dependencies on private repositories unsupported" "$(grep -c 'not supported' "$HERE/stacks/flutter.md")" '^[1-9]'

# The packages CI checks formatting after pub get: dart format reads the package's language version from it.
fmt=$(awk '/- name: Check formatting/,/dart format --output=none/' "$HERE/.github/workflows/kskill-ci-packages.yml")
check "packages: pub get before dart format" "$(grep -c 'pub get --enforce-lockfile' <<<"$fmt")" '^2$'

echo "$pass passed, $failed failed"
[ "$failed" -eq 0 ]
