# This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL was
# not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.
# shellcheck shell=bash
# Clones the repository's submodules (a private lib behind an SSH, HTTPS or relative GitHub URL) over HTTPS with a
# read-only token of the automation App (the workflow mints it for the library repository). A relative URL (`../lib.git`)
# is resolved against this repository's owner/name, GITHUB_REPOSITORY (kskill-gitmodules.sh pin): each organisation's
# copy of the same .gitmodules reaches its own fork of the library.
# The token is given to git through GIT_CONFIG_* variables of this process only: it is never written to
# .gitmodules, .git/config or any file, so no later `git add` can publish it, and the submodules keep their
# committed URLs. Never prints the token. No credential helper either: after a clone that authenticated, git hands the
# credential to every configured helper, and on a macOS runner the system config's osxkeychain then stores it in the
# login keychain as github.com's. Xcode's package resolution (SwiftPM, downloading a binary artifact from github.com)
# looks that host up in the keychain, finds an item only git-credential-osxkeychain may read, and waits forever on an
# access prompt nobody can answer: `flutter build ios` hangs on "Xcode is fetching Swift Package Manager dependencies".
#
# Usage, from the repository root, with SUBMODULE_TOKEN in the environment: bash .github/scripts/kskill-checkout-submodules.sh
set -euo pipefail

[ -n "${SUBMODULE_TOKEN:-}" ] || { echo "::error::No SUBMODULE_TOKEN: the variable KSKILL_TOKEN_BROKER_URL are not set, or not available to this run (fork PRs never get secrets). They clone the private submodules." >&2; exit 1; }
[ -f .gitmodules ] || { echo "No .gitmodules: nothing to clone."; exit 0; }

# url.<base>.insteadOf, twice: SSH and HTTPS forms of github.com both resolve to the authenticated base.
export GIT_CONFIG_COUNT=3
export GIT_CONFIG_KEY_0="url.https://x-access-token:${SUBMODULE_TOKEN}@github.com/.insteadOf"
export GIT_CONFIG_VALUE_0="git@github.com:"
export GIT_CONFIG_KEY_1="url.https://x-access-token:${SUBMODULE_TOKEN}@github.com/.insteadOf"
export GIT_CONFIG_VALUE_1="https://github.com/"
# An empty credential.helper clears the helpers every config file set (the system's osxkeychain on macOS, see above).
export GIT_CONFIG_KEY_2=credential.helper
export GIT_CONFIG_VALUE_2=
# Without the global config: git applies one insteadOf, the longest match, the first one read on a tie, and a job that
# ran kskill-app-tokens.mjs --install has a global git@github.com: -> https://github.com/ rewrite read before these,
# whose credential helper holds no token for the library's owner ("could not read Username").
export GIT_CONFIG_GLOBAL=/dev/null

git submodule sync --recursive
git submodule init
bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/kskill-gitmodules.sh" pin
git submodule update --init --recursive
git submodule status --recursive
