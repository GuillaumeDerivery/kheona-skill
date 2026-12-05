#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL was
# not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.
# The parent's notice to its forks: `repository_dispatch` `upstream-updated` (payload `sha`) to each fork of
# GITHUB_REPOSITORY, under any owner, whose inbox then syncs it (kskill-inbox.yml sync-upstream). Run on every push to
# the parent's default branch (kskill-sync-upstream.yml) and after a library's release (kskill-release-please.yml), so a
# library fork mirrors the new tag once its commit is there.
# GET repos/<this>/forks answers with what this owner's token sees: a private fork under another owner is missing. So
# each owner's installation is listed too, with that owner's token (the gh wrapper picks it from GH_REPO), and its forks
# whose parent is this repository are kept.
# Env: GITHUB_REPOSITORY, SHA, KSKILL_APP_TOKENS (kskill-app-tokens.mjs --install). A fork it cannot notify: a warning.
set -euo pipefail

: "${KSKILL_APP_TOKENS:?KSKILL_APP_TOKENS is not set}" "${SHA:?SHA is not set}"
summary=${GITHUB_STEP_SUMMARY:-/dev/null}
forks="$(gh api "repos/$GITHUB_REPOSITORY/forks" --paginate --jq '.[].full_name' || true)"
self="$(tr '[:upper:]' '[:lower:]' <<<"$GITHUB_REPOSITORY")"
for owner in $(jq -r 'keys[]' "$KSKILL_APP_TOKENS"); do
  candidates="$(GH_REPO="$owner/-" gh api installation/repositories --paginate \
    --jq '.repositories[] | select(.fork and (.archived | not)) | .full_name')" ||
    { echo "::warning::Could not list the repositories of $owner: its forks may be missed."; continue; }
  for repo in $candidates; do
    parent="$(gh api "repos/$repo" --jq '.parent.full_name // "" | ascii_downcase' 2>/dev/null || true)"
    [ "$parent" != "$self" ] || forks="$forks $repo"
  done
done
forks="$(tr ' ' '\n' <<<"$forks" | sed '/^$/d' | sort -fu)"
if [ -z "$forks" ]; then echo "No fork to notify."; exit 0; fi
for fork in $forks; do
  if gh api "repos/$fork/dispatches" -f event_type=upstream-updated -f "client_payload[sha]=$SHA" --silent; then
    echo "Notified $fork" | tee -a "$summary"
  else
    echo "::warning::Could not notify $fork (no access, or Actions disabled there)."
  fi
done
