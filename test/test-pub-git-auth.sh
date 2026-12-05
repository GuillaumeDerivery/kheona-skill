#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL was
# not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.
# .github/scripts/kskill-pub-git-auth.sh: a private git dependency of the owner gets the rewrite, masked, in the job's
# environment or a git config file, and nothing in the working tree; no such dependency, nothing asked for.
set -uo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd); S="$HERE/.github/scripts/kskill-pub-git-auth.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
pass=0 failed=0
check() { if [[ $2 =~ $3 ]]; then pass=$((pass+1)); echo "ok   $1"; else failed=$((failed+1)); echo "FAIL $1 (got: $2)"; fi; }
export GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
TOK=ghs_testtoken0123456789

repo() { # repo <dir>: a committed app whose lockfile names a git dependency of owner "org"
  mkdir -p "$1/packages/flutter/client"; git -C "$1" init -q
  printf 'name: app\ndependencies:\n  sdk_x:\n    git:\n      url: git@github.com:org/sdk.git\n      path: packages/x\n      ref: v1.2.3\n' > "$1/pubspec.yaml"
  printf 'packages:\n  sdk_x:\n    source: git\n    description:\n      url: "git@github.com:org/sdk.git"\n' > "$1/pubspec.lock"
  printf 'name: client\n' > "$1/packages/flutter/client/pubspec.yaml"
  git -C "$1" add -A; git -C "$1" commit -qm init
}
run() { # run <dir> [args]: the script with a fake runner environment; prints its output then the files it wrote
  local d=$1; shift
  : > "$T/env"; : > "$T/out"
  (cd "$d" && env -u GIT_CONFIG_COUNT GITHUB_REPOSITORY_OWNER=org GITHUB_ENV="$T/env" GITHUB_OUTPUT="$T/out" RUNNER_TEMP="$T" \
    PUB_GIT_TOKEN="${TOKEN-$TOK}" KSKILL_TOKEN_BROKER_URL=https://broker.example.com bash "$S" setup "$@" 2>&1)
}

R=$T/app; repo "$R"
out=$(run "$R")
check "needed: said so"                     "$(cat "$T/out")" 'needed=true'
check "the token is masked"                 "$out" "::add-mask::$TOK"
env_lines=$(cat "$T/env")
check "three rules for the owner"           "$(grep -c '^GIT_CONFIG_KEY_' <<<"$env_lines")" '^3$'
check "... SSH form"                        "$env_lines" "GIT_CONFIG_VALUE_0=git@github.com:org/"
check "... ssh:// form"                     "$env_lines" "GIT_CONFIG_VALUE_1=ssh://git@github.com/org/"
check "... HTTPS form"                      "$env_lines" "GIT_CONFIG_VALUE_2=https://github.com/org/"
check "... the count"                       "$env_lines" "GIT_CONFIG_COUNT=3"
check "the base carries the token, for the owner only" "$(grep '^GIT_CONFIG_KEY_0=' <<<"$env_lines")" "^GIT_CONFIG_KEY_0=url\.https://x-access-token:$TOK@github\.com/org/\.insteadOf$"
# git resolves an SSH URL of the owner to the authenticated HTTPS one, and leaves another owner's alone.
resolved=$(set -a; while IFS='=' read -r k v; do export "$k=$v"; done < "$T/env"; \
  git -C "$R" ls-remote --get-url git@github.com:org/sdk.git; git -C "$R" ls-remote --get-url git@github.com:other/sdk.git)
check "git rewrites the owner's SSH URL"    "$(head -1 <<<"$resolved")" "^https://x-access-token:$TOK@github\.com/org/sdk\.git$"
check "... not another owner's"             "$(tail -1 <<<"$resolved")" '^git@github\.com:other/sdk\.git$'
check "nothing changed in the working tree" "$(git -C "$R" status --porcelain)" '^$'
check "the token is in no file of the tree" "$(grep -rl "$TOK" "$R" 2>/dev/null | wc -l | tr -d ' ')" '^0$'
check "nor in the checkout's git config"    "$(git -C "$R" config --local --list | grep -c x-access-token)" '^0$'

# After rules the job already has: appended, not overwritten.
: > "$T/env"
(cd "$R" && GIT_CONFIG_COUNT=2 GITHUB_REPOSITORY_OWNER=org GITHUB_ENV="$T/env" GITHUB_OUTPUT="$T/out" RUNNER_TEMP="$T" PUB_GIT_TOKEN=$TOK bash "$S" setup > /dev/null 2>&1)
check "existing GIT_CONFIG_* kept: numbered after them" "$(grep -c '^GIT_CONFIG_KEY_[234]=' "$T/env"):$(grep '^GIT_CONFIG_COUNT' "$T/env")" '^3:GIT_CONFIG_COUNT=5$'

# A Docker build: a git config file for a BuildKit secret, nothing in the job's environment.
out=$(run "$R" --gitconfig "$T/kskill-gitconfig")
check "gitconfig: written, said where"      "$(cat "$T/out")" "gitconfig=$T/kskill-gitconfig"
check "... the rules in it"                 "$(git config --file "$T/kskill-gitconfig" --get-all "url.https://x-access-token:$TOK@github.com/org/.insteadOf" | tr '\n' ' ')" '^git@github.com:org/ ssh://git@github.com/org/ https://github.com/org/ $'
check "... owner-only permissions"          "$(ls -l "$T/kskill-gitconfig" | cut -c1-10)" '^-rw-------$'
check "... nothing in the job's environment" "$(wc -c < "$T/env" | tr -d ' ')" '^0$'

# Another owner's dependency only, or none: no token asked for, nothing written.
R2=$T/public; mkdir -p "$R2"; git -C "$R2" init -q
printf 'dependencies:\n  x:\n    git: https://github.com/someone/else.git\n' > "$R2/pubspec.yaml"
out=$(TOKEN='' run "$R2")
check "another owner's git dependency: not needed" "$(cat "$T/out")" '^needed=false$'
check "... nothing written"                 "$(wc -c < "$T/env" | tr -d ' ')" '^0$'

# The owner spelled differently in the file: the rule follows the file's spelling.
R3=$T/case; mkdir -p "$R3"; printf 'x:\n  git: https://github.com/ORG/sdk.git\n' > "$R3/pubspec.yaml"
run "$R3" > /dev/null
check "the file's spelling of the owner"    "$(cat "$T/env")" 'GIT_CONFIG_VALUE_2=https://github.com/ORG/'

# Generated folders are not read.
R4=$T/gen; mkdir -p "$R4/build" "$R4/.dart_tool"; printf 'url: git@github.com:org/x.git\n' > "$R4/build/pubspec.lock"; cp "$R4/build/pubspec.lock" "$R4/.dart_tool/pubspec.lock"
run "$R4" > /dev/null
check "build/ and .dart_tool/ are not read" "$(cat "$T/out")" '^needed=false$'

# The broker refuses: a warning, the job goes on (a public dependency needs no token).
out=$(cd "$R" && env -u PUB_GIT_TOKEN GITHUB_REPOSITORY_OWNER=org GITHUB_ENV="$T/env" GITHUB_OUTPUT="$T/out" RUNNER_TEMP="$T" \
  KSKILL_TOKEN_BROKER_URL=https://broker.example.com ACTIONS_ID_TOKEN_REQUEST_URL='' bash "$S" setup 2>&1); rc=$?
check "no token: exit 0 with a warning naming the policy" "$rc:$out" '^0:.*::warning::No token for org.*shared\.org'
check "... no stray token file in the runner's temp" "$(find "$T" -maxdepth 1 -name 'kskill-token.*' | wc -l | tr -d ' ')" '^0$'

# Wired before every pub get: each `flutter pub get` step of a workflow comes after the setup in its job.
W=$HERE/.github/workflows
for f in kskill-ci-flutter.yml kskill-deliver-flutter.yml; do
  gets=$(grep -c 'run: flutter pub get' "$W/$f"); auths=$(grep -c 'kskill-pub-git-auth.sh" setup' "$W/$f")
  check "$f: a setup per pub get ($gets)" "$auths" "^$gets$"
  bad=$(awk '/kskill-pub-git-auth.sh" setup/ { a = 1 } /^  [a-z-]+:$/ { a = 0 } /run: flutter pub get/ && !a { print FILENAME ":" NR }' "$W/$f")
  check "$f: no pub get before its job's setup" "$bad" '^$'
done
check "the packages' matrix job sets it up for its package" "$(grep -c 'kskill-pub-git-auth.sh" setup "$PKG"' "$W/kskill-ci-packages.yml")" '^1$'
# The web image: a BuildKit secret file, never a build argument; the file deleted after the build.
check "deploy: the git config as a BuildKit secret" "$(grep -c "format('kskill_gitconfig={0}', steps.pubgit.outputs.gitconfig)" "$W/kskill-deploy.yml")" '^1$'
check "... into build-push-action's secret-files" "$(grep -c 'secret-files: ${{ inputs.secret-files }}' "$HERE/.github/actions/kskill-deploy-eks/action.yml")" '^1$'
check "... never a build argument" "$(grep -n 'build-args' "$HERE/.github/actions/kskill-deploy-eks/action.yml" "$W/kskill-deploy.yml" | grep -ci 'gitconfig\|pubgit\|token')" '^0$'
check "... deleted after the build" "$(grep -A4 "name: Delete the build's git config" "$W/kskill-deploy.yml" | tr '\n' ' ')" "if: always\(\).*rm -f"
# The jobs that mint it carry the OIDC identity.
for job in android ios ios-packages flutter; do
  f=$W/kskill-deliver-flutter.yml; [ "$job" = ios-packages ] && f=$W/kskill-ci-flutter.yml; [ "$job" = flutter ] && f=$W/kskill-ci-packages.yml
  check "$job: id-token: write" "$(awk -v j="  $job:" '$0 == j { f = 1; next } f && /^  [a-z-]+:$/ { exit } f' "$f" | grep -c 'id-token: write')" '^1$'
done

echo "$pass passed, $failed failed"
[ "$failed" -eq 0 ]
