#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL was
# not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.
# A library's release notice to the repositories that use it: `repository_dispatch` <EVENT> with the payload `tag` and
# `repository` (LIBRARY), one notice per tag, to every non-fork, non-archived repository carrying <TOPIC>
# (scripts/kskill-repos.sh) whose .gitmodules is LIBRARY (any URL form; a relative one resolved against that
# repository, kskill-gitmodules.sh).
# Only the repositories of LIBRARY's own owner, never across owners: another organisation holds its own fork of the
# library, which receives the change through its upstream sync and sends this same notice to its own organisation
# (kskill-sync-upstream.yml's fork-release). Run by kskill-release-please.yml after a release (the parent) and by the
# fork-release of a library fork, with that fork as LIBRARY.
# Env: LIBRARY (owner/name), TAGS (one per line), TOPIC, EVENT; gh signed in for LIBRARY's owner (kskill-app-tokens.mjs
# --install, or GH_TOKEN), KSKILL_APP_TOKENS for kskill-repos.sh (only LIBRARY's owner's token is used).
# KSKILL_REPOS_FROM: a listing file for kskill-repos.sh --from (tests). Exit 1 when a notice could not be sent.
set -euo pipefail

: "${LIBRARY:?LIBRARY is not set}" "${TOPIC:?TOPIC is not set}" "${EVENT:?EVENT is not set}"
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
summary=${GITHUB_STEP_SUMMARY:-/dev/null}
owner=$(tr '[:upper:]' '[:lower:]' <<<"${LIBRARY%%/*}")
tags=$(tr ' ' '\n' <<<"${TAGS:-}" | sed '/^$/d')
[ -n "$tags" ] || { echo "No tag: nobody notified."; exit 0; }

own_tokens=$(mktemp); gitmodules=$(mktemp)
trap 'rm -f "$own_tokens" "$gitmodules"' EXIT
# The listing from this owner's installation alone.
if [ -n "${KSKILL_APP_TOKENS:-}" ]; then
  jq --arg o "$owner" 'with_entries(select(.key == $o))' "$KSKILL_APP_TOKENS" > "$own_tokens"
  [ "$(jq length "$own_tokens")" -gt 0 ] || { echo "::error::No token for $owner: its repositories cannot be listed."; exit 1; }
  export KSKILL_APP_TOKENS=$own_tokens
fi
candidates=$(bash "$here/../../scripts/kskill-repos.sh" --topic "$TOPIC" --forks exclude --exclude "$LIBRARY" \
  ${KSKILL_REPOS_FROM:+--from "$KSKILL_REPOS_FROM"})
failed=0; notified=0
for repo in $candidates; do
  # Never across owners, whatever the listing holds.
  [ "$(tr '[:upper:]' '[:lower:]' <<<"${repo%%/*}")" = "$owner" ] || continue
  gh api "repos/$repo/contents/.gitmodules" --jq .content 2>/dev/null | base64 -d > "$gitmodules" 2>/dev/null || : > "$gitmodules"
  if ! bash "$here/kskill-gitmodules.sh" --file "$gitmodules" --self "$repo" uses "$LIBRARY"; then
    echo "::warning::$repo carries the topic $TOPIC but has no $LIBRARY submodule: not notified."; continue
  fi
  for tag in $tags; do
    if gh api "repos/$repo/dispatches" -f "event_type=$EVENT" -f "client_payload[tag]=$tag" -f "client_payload[repository]=$LIBRARY" --silent; then
      echo "Notified $repo of $tag ($EVENT)" >> "$summary"; notified=$((notified + 1))
    else
      echo "::error::Could not notify $repo of $tag"; failed=1
    fi
  done
done
[ "$notified" -gt 0 ] || echo "::warning::No repository of $owner with the topic $TOPIC uses $LIBRARY as a submodule: $(tr '\n' ' ' <<<"$tags")was announced to nobody."
exit "$failed"
