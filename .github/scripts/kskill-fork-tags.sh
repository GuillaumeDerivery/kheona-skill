# This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL was
# not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.
# shellcheck shell=bash
# A library fork's copy of its parent's release tags. The fork is write-free: its only changes are the parent's commits
# (the upstream sync, auto-merged) and these tags, so its consumers' bump jobs find each release by the fork's URL.
# Run by kskill-sync-upstream.yml's fork-release (.github/actions/kskill-fork-release), in the fork's checkout, with the
# remotes `origin` (the fork, pushed with the App token) and $UPSTREAM (the parent, read-only; default `upstream`).
#   - a parent release tag (vX.Y.Z or <component>-vX.Y.Z) the fork lacks, whose commit is on the fork's default branch:
#     pushed as it is (an annotated tag keeps its object), never forced;
#   - one whose commit is not on the fork's default branch yet (a sync not merged): waits for a later run, so a tag never
#     points at code the fork does not have;
#   - one the fork has at the same commit: left alone; at another commit: reported (an error and the step summary),
#     never moved or deleted; the run fails after the others are pushed.
# Any other tag of the parent is not copied; the fork never deletes a tag. Writes created= (the tags pushed, space
# separated), waiting= and conflicts= (counts) to $GITHUB_OUTPUT. Env: BASE (the fork's default branch), UPSTREAM.
# Usage: BASE=main bash kskill-fork-tags.sh
set -euo pipefail

: "${BASE:?BASE, the default branch of the fork, is not set}"
out=${GITHUB_OUTPUT:-/dev/null}
summary=${GITHUB_STEP_SUMMARY:-/dev/null}
ns=refs/kskill-mirror

# The parent's tags into a namespace of this clone only (never a local refs/tags/ that a push could mistake), and the
# fork's branch as it is now (after a fast-forward this run pushed).
up=${UPSTREAM:-upstream}
git fetch --quiet --no-tags "$up" "+refs/tags/*:$ns/upstream/*"
git fetch --quiet --no-tags origin "+refs/heads/$BASE:$ns/fork-head"
head=$(git rev-parse "$ns/fork-head")

# The fork's tags, "name<TAB>commit" (the peeled ^{} line of an annotated tag wins).
fork_tags=$(git ls-remote --tags origin | awk -F'\t' '
  { n = $2; sub(/^refs\/tags\//, "", n) }
  n ~ /\^\{\}$/ { sub(/\^\{\}$/, "", n); peeled[n] = $1; next }
  { plain[n] = $1 }
  END { for (n in plain) print n "\t" (n in peeled ? peeled[n] : plain[n]) }')

push=() waiting=() conflicts=()
while read -r ref; do
  name=${ref#"$ns/upstream/"}
  [[ "$name" =~ ^([A-Za-z0-9._-]+-)?v[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue          # not a release tag
  commit=$(git rev-parse --verify --quiet "$ref^{commit}") || continue   # a tag of a tree or a blob: not a release
  have=$(awk -F'\t' -v n="$name" '$1 == n { print $2; exit }' <<<"$fork_tags")
  if [ -n "$have" ]; then
    [ "$have" = "$commit" ] || conflicts+=("$name: ${have:0:12} here, ${commit:0:12} in the parent")
  elif git merge-base --is-ancestor "$commit" "$head"; then
    push+=("$ref:refs/tags/$name")
  else
    waiting+=("$name")
  fi
done < <(git for-each-ref --format='%(refname)' "$ns/upstream/")

# No --force: git refuses to move a tag the fork has meanwhile, and the run says so.
if [ ${#push[@]} -gt 0 ]; then
  for ((i = 0; i < ${#push[@]}; i += 50)); do git push --quiet origin "${push[@]:i:50}"; done
  echo "Mirrored ${#push[@]} tag(s) from the parent: $(printf '%s ' "${push[@]##*refs/tags/}")" | tee -a "$summary"
fi
[ ${#waiting[@]} -eq 0 ] ||
  echo "${#waiting[@]} tag(s) wait until their commit is on $BASE (a sync PR to merge): $(printf '%s ' "${waiting[@]}")" | tee -a "$summary"
for c in ${conflicts[@]+"${conflicts[@]}"}; do
  echo "::error::Tag ${c%%:*} differs from the parent's (${c#*: }): left as it is. A person decides which commit it names."
  echo "Tag differs from the parent's, left as it is: $c" >> "$summary"
done
[ ${#push[@]} -gt 0 ] || [ ${#waiting[@]} -gt 0 ] || [ ${#conflicts[@]} -gt 0 ] || echo "Every release tag of the parent is already here." | tee -a "$summary"
created=""
for p in ${push[@]+"${push[@]}"}; do created="$created ${p##*refs/tags/}"; done
{ echo "created=${created# }"; echo "waiting=${#waiting[@]}"; echo "conflicts=${#conflicts[@]}"; } >> "$out"
git for-each-ref --format='delete %(refname)' "$ns/" | git update-ref --stdin
[ ${#conflicts[@]} -eq 0 ]
