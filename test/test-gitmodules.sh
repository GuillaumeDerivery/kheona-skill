#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL was
# not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.
# .github/scripts/kskill-gitmodules.sh: every URL form, a relative one resolved against the repository's own owner/name
# (../x.git, ../x, ../../o/x), and the clone of kskill-checkout-submodules.sh reaching the library of whichever
# organisation holds the repository. Offline: local bare repositories stand in for GitHub.
set -uo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd); G="$HERE/.github/scripts/kskill-gitmodules.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
pass=0 failed=0
check() { if [[ $2 =~ $3 ]]; then pass=$((pass+1)); echo "ok   $1"; else failed=$((failed+1)); echo "FAIL $1 (got: $2)"; fi; }
export GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
unset GITHUB_REPOSITORY

cat > "$T/gm" <<'EOF'
[submodule "ssh"]
	path = a
	url = git@github.com:Org/one.git
[submodule "sshurl"]
	path = b
	url = ssh://git@github.com/org/two
[submodule "https"]
	path = c
	url = https://github.com/org/three.git/
[submodule "rel"]
	path = submodules/lib
	url = ../lib.git
[submodule "relnogit"]
	path = d
	url = ../sdk
[submodule "relother"]
	path = e
	url = ../../other/tool.git
[submodule "elsewhere"]
	path = f
	url = https://example.com/x/y.git
[submodule "dot"]
	path = g
	url = ./nested
EOF
gm() { bash "$G" --file "$T/gm" "$@"; }
list=$(gm --self acme/app list 2>&1)
check "SSH"                         "$(grep '^a	' <<<"$list")" '^a	Org/one$'
check "ssh:// URL"                  "$(grep '^b	' <<<"$list")" '^b	org/two$'
check "HTTPS, .git and slash"       "$(grep '^c	' <<<"$list")" '^c	org/three$'
check "relative ../lib.git"         "$(grep '^submodules/lib	' <<<"$list")" '^submodules/lib	acme/lib$'
check "relative ../sdk"             "$(grep '^d	' <<<"$list")" '^d	acme/sdk$'
check "relative ../../other/tool.git" "$(grep '^e	' <<<"$list")" '^e	other/tool$'
check "not GitHub: no name"         "$(grep '^f	' <<<"$list")" '^f	$'
check "./nested: not a repository"  "$(grep '^g	' <<<"$list")" '^g	$'
check "another owner, the same file: its own library" "$(gm --self Fork-Org/app repo-of submodules/lib)" '^Fork-Org/lib$'
check "path-of, case ignored"       "$(gm --self acme/app path-of ACME/Lib)" '^submodules/lib$'
gm --self acme/app path-of acme/none > /dev/null; check "path-of an absent repository: exit 1" "$?" '^1$'
gm --self acme/app uses org/two; check "uses: an SSH one" "$?" '^0$'
gm --self acme/app uses upstream/lib; check "uses: the parent's library, not this organisation's: no" "$?" '^1$'
gm --self acme/app uses-lib upstream/lib; check "uses-lib: this organisation's fork of it (same name, own owner)" "$?" '^0$'
gm --self acme/app uses-lib upstream/nothing; check "uses-lib: another name: no" "$?" '^1$'
check "repo-of a relative one"      "$(gm --self acme/app repo-of d)" '^acme/sdk$'
GITHUB_REPOSITORY=env/app bash "$G" --file "$T/gm" repo-of d > "$T/o"; check "self: GITHUB_REPOSITORY by default" "$(cat "$T/o")" '^env/sdk$'
mkdir -p "$T/clone"; git -C "$T/clone" init -q; git -C "$T/clone" remote add origin git@github.com:orig/app.git; cp "$T/gm" "$T/clone/.gitmodules"
check "self: else the origin remote" "$(cd "$T/clone" && bash "$G" repo-of d)" '^orig/sdk$'
check "no .gitmodules: list is empty" "$(cd "$T" && bash "$G" --self a/b list)" '^$'

# pin, then a real clone: one consumer .gitmodules (../lib.git), two organisations, each with its own library (the
# fork holds the parent's commits).
mkdir -p "$T/gh/acme" "$T/gh/fork-org"; git init -q --bare -b main "$T/gh/acme/lib.git"
git clone -q "$T/gh/acme/lib.git" "$T/w" 2>/dev/null
(cd "$T/w" && echo lib > f && git add f && git commit -qm lib && git push -q origin main)
git clone -q --bare "$T/gh/acme/lib.git" "$T/gh/fork-org/lib.git"
git init -q --bare -b main "$T/gh/acme/app.git"
git clone -q "$T/gh/acme/app.git" "$T/app" 2>/dev/null
git -C "$T/app" -c protocol.file.allow=always submodule add -q "$T/gh/acme/lib.git" submodules/lib 2>/dev/null
git -C "$T/app" config --file .gitmodules submodule.submodules/lib.url ../lib.git
git -C "$T/app" add -A; git -C "$T/app" commit -qm app; git -C "$T/app" push -q origin main
# Each organisation's copy of the app: the same commit, the same .gitmodules.
git clone -q --bare "$T/gh/acme/app.git" "$T/gh/fork-org/app.git"
printf '[protocol "file"]\n\tallow = always\n' > "$T/sys"
for o in acme fork-org; do
  git clone -q "$T/gh/$o/app.git" "$T/c-$o" 2>/dev/null
  # origin deliberately elsewhere: pin resolves against GITHUB_REPOSITORY, not against origin.
  git -C "$T/c-$o" remote set-url origin "file://$T/nowhere/app.git"
  out=$(cd "$T/c-$o" && GIT_CONFIG_NOSYSTEM='' GIT_CONFIG_SYSTEM="$T/sys" GITHUB_REPOSITORY="$o/app" SUBMODULE_TOKEN=tok KSKILL_GIT_BASE="file://$T/gh/" \
    bash "$HERE/.github/scripts/kskill-checkout-submodules.sh" 2>&1); rc=$?
  check "$o: checkout-submodules clones the relative submodule from $o/lib" "$rc:$(git -C "$T/c-$o/submodules/lib" remote get-url origin 2>/dev/null):$(cat "$T/c-$o/submodules/lib/f" 2>/dev/null)" "^0:file://$T/gh/$o/lib\\.git:lib$"
  check "$o: .gitmodules keeps ../lib.git" "$(git -C "$T/c-$o" config --file .gitmodules submodule.submodules/lib.url)" '^\.\./lib\.git$'
  check "$o: the token in no file" "$(grep -rl 'x-access-token:tok' "$T/c-$o/.git" "$T/c-$o/.gitmodules" 2>/dev/null | wc -l | tr -d ' ')" '^0$'
done
check "pin says what it resolved" "$out" 'Submodule submodules/lib: \.\./lib\.git is fork-org/lib'

echo "gitmodules: $pass passed, $failed failed"
[ "$failed" = 0 ]
