#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL was
# not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.
# Offline test of kskill-inbox.yml's sync-upstream job, fork side ("Merge upstream"): the step's own script, extracted
# from the workflow, run against local repositories (the parent's HTTPS URL is redirected to a local bare repository
# with git's insteadOf) and a fake gh. Each case reads the step's outputs and exit code.
set -uo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
pass=0; failn=0
check() { # check <name> <output> <grep -E pattern> [absent]
  if { [ "${4:-}" = absent ] && ! grep -qE "$3" <<<"$2"; } || { [ "${4:-}" != absent ] && grep -qE "$3" <<<"$2"; }; then
    pass=$((pass+1)); echo "ok   $1"
  else failn=$((failn+1)); echo "FAIL $1 (pattern $3${4:+, $4})"; printf '     %s\n' "${2//$'\n'/$'\n'     }"; fi
}

# The step's script: the `run: |` block after `- name: Merge upstream`, up to the next blank line, de-indented.
awk '/- name: Merge upstream/ { f = 1 } f && /run: \|/ { r = 1; next } r && /^$/ { exit } r { sub(/^          /, ""); print }' \
  "$HERE/.github/workflows/kskill-inbox.yml" > "$T/merge.sh"
[ -s "$T/merge.sh" ] || { echo "FAIL could not extract the Merge upstream script"; exit 1; }
# The next step's: `- name: Fast-forward to the parent`.
awk '/- name: Fast-forward to the parent/ { f = 1 } f && /run: \|/ { r = 1; next } r && /^$/ { exit } r { sub(/^          /, ""); print }' \
  "$HERE/.github/workflows/kskill-inbox.yml" > "$T/ff.sh"
[ -s "$T/ff.sh" ] || { echo "FAIL could not extract the Fast-forward script"; exit 1; }
grep -q merge-upstream "$T/ff.sh" && { echo "FAIL the fast-forward still calls merge-upstream (403 on a private parent under another owner)"; exit 1; }

mkdir -p "$T/bin"
cat > "$T/bin/gh" <<'GH'
#!/usr/bin/env bash
# repos/<parent> --jq .default_branch
echo main
GH
chmod +x "$T/bin/gh"

export GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

# case <name> <setup function>: a parent bare repository and a fork clone, shaped by the setup, then the step.
run_case() {
  local d="$T/$1"; mkdir -p "$d"
  git init -q --bare -b main "$d/parent.git"
  git clone -q "$d/parent.git" "$d/seed" 2>/dev/null
  (cd "$d/seed" && echo base > a.txt && git add a.txt && git commit -qm base && git push -q origin main)
  git clone -q "$d/parent.git" "$d/fork"
  "$2" "$d"
  : > "$d/out"
  (cd "$d/fork" && env PATH="$T/bin:$PATH" GIT_CONFIG_GLOBAL="$d/gitconfig" HOME="$d" \
     GITHUB_REPOSITORY=o/fork GITHUB_OUTPUT="$d/out" GITHUB_STEP_SUMMARY=/dev/null RUNNER_TEMP="$d" \
     BRANCH=chore/sync-upstream UPSTREAM_TOKEN=up APP_TOKEN=app parent=o/parent \
     bash -c "git config --global url.\"$d/parent.git\".insteadOf 'https://x-access-token:up@github.com/o/parent.git'; bash -e -o pipefail '$T/merge.sh'" \
     > "$d/log" 2>&1; echo "rc=$?")
  cat "$d/out"; cat "$d/log"
}

parent_commit() { (cd "$1/seed" && echo "$2" >> "${3:-b.txt}" && git add -A && git commit -qm "$2" && git push -q origin main); }
fork_commit() { (cd "$1/fork" && echo "$2" >> "${3:-c.txt}" && git add -A && git commit -qm "$2"); }

current() { :; }
out=$(run_case current current)
check "same commit: current"                   "$out" '^status=current$'

behind() { parent_commit "$1" p1; }
out=$(run_case behind behind)
check "behind, nothing of its own: fast-forward" "$out" '^status=fastforward$'
check "... one commit behind"                   "$out" '^behind=1$'

own() { parent_commit "$1" p1; fork_commit "$1" f1; }
out=$(run_case own own)
check "commits of its own: merged on the sync branch" "$out" '^status=merged$'
check "... counted, with the warning"           "$out" '^own=1$'

conflict() { parent_commit "$1" parent-side a.txt; fork_commit "$1" fork-side a.txt; }
out=$(run_case conflict conflict)
check "conflicting edits: conflict, exit 0"     "$out" '^rc=0$'
check "... status conflict"                      "$out" '^status=conflict$'
check "... the file named"                       "$(cat "$T/conflict/conflicts.txt")" '^a.txt$'

unrelated() { # the parent's history rewritten: a new root, nothing in common with the fork
  (cd "$1/seed" && git switch -q --orphan new && echo rewritten > a.txt && git add a.txt &&
     git commit -qm rewritten && git push -q --force origin new:main)
}
out=$(run_case unrelated unrelated)
check "rewritten parent: no crash, exit 0"       "$out" '^rc=0$'
check "... status unrelated"                     "$out" '^status=unrelated$'
check "... no merge attempted"                   "$out" 'refusing to merge unrelated histories' absent
check "... said in a warning"                    "$out" 'shares no commit'

# The fast-forward itself: the fork's own remote (o/fork, redirected to a bare repository) receives the parent's
# commits as they are, after the Merge upstream step. Both steps share the runner's global git config.
run_ff() { # run_ff <name> <after-merge hook>
  local d="$T/$1"; mkdir -p "$d"
  git init -q --bare -b main "$d/parent.git"
  git clone -q "$d/parent.git" "$d/seed" 2>/dev/null
  (cd "$d/seed" && echo base > a.txt && git add a.txt && git commit -qm base && git push -q origin main)
  git clone -q --bare "$d/parent.git" "$d/fork.git"
  git clone -q "$d/fork.git" "$d/fork"
  (cd "$d/fork" && git remote set-url origin https://github.com/o/fork)
  parent_commit "$d" p1; parent_commit "$d" p2
  : > "$d/out"
  (cd "$d/fork" && env PATH="$T/bin:$PATH" GIT_CONFIG_GLOBAL="$d/gitconfig" HOME="$d" \
     GITHUB_REPOSITORY=o/fork GITHUB_OUTPUT="$d/out" GITHUB_STEP_SUMMARY=/dev/null RUNNER_TEMP="$d" \
     BRANCH=chore/sync-upstream BASE=main UPSTREAM_TOKEN=up APP_TOKEN=app parent=o/parent \
     bash -c "git config --global url.\"$d/parent.git\".insteadOf 'https://x-access-token:up@github.com/o/parent.git'
              bash -e -o pipefail '$T/merge.sh' || exit 9
              git config --global --get-regexp '^url\..*insteadof$' > \"$d/urls\"
              git config --global --remove-section 'url.https://x-access-token:app@github.com/o/fork'
              git config --global url.\"$d/fork.git\".insteadOf 'https://github.com/o/fork'
              $2
              export PARENT=o/parent PARENT_BRANCH=\$(sed -n 's/^parent_branch=//p' \"$d/out\") BEHIND=\$(sed -n 's/^behind=//p' \"$d/out\")
              bash -e -o pipefail '$T/ff.sh'" > "$d/log" 2>&1; echo "rc=$?")
  cat "$d/log"; cat "$d/urls" 2>/dev/null
  echo "fork=$(git -C "$d/fork.git" rev-parse main)"; echo "parent=$(git -C "$d/parent.git" rev-parse main)"
  echo "merges=$(git -C "$d/fork.git" rev-list --merges --count main)"
}
out=$(run_ff ff :)
check "fast-forward: pushed, exit 0"             "$out" '^rc=0$'
f=$(sed -n 's/^fork=//p' <<<"$out"); p=$(sed -n 's/^parent=//p' <<<"$out")
check "... the fork's main is the parent's commit" "$([ -n "$f" ] && [ "$f" = "$p" ] && echo same)" '^same$'
check "... no merge commit"                      "$out" '^merges=0$'
check "... pushed with the fork's App token"     "$out" '^url\.https://x-access-token:app@github\.com/o/fork\.insteadof https://github\.com/o/fork$'
check "... two new commits said"                 "$out" 'fast-forwarded to o/parent \(2 new commit'

moved() { # the fork's main moved after the read: the push is refused, never forced
  echo "(git clone -q '$T/moved/fork.git' '$T/moved/other' && cd '$T/moved/other' && echo x > m.txt && git add m.txt && git commit -qm moved && git push -q origin main)"
}
out=$(run_ff moved "$(moved)")
check "branch moved meanwhile: refused, non-zero" "$out" '^rc=0$' absent
check "... as a non-fast-forward"                "$out" 'rejected'
f=$(sed -n 's/^fork=//p' <<<"$out"); p=$(sed -n 's/^parent=//p' <<<"$out")
check "... the fork's main left alone"           "$([ "$f" != "$p" ] && echo kept)" '^kept$'

echo "$pass passed, $failn failed"; [ "$failn" = 0 ]
