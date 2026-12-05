<!-- This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL was
     not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/. -->

# Private libraries across organisations

A private library (a Node library, a multi-package Flutter SDK) is used by repositories of several organisations. Its
code is intellectual property: **each organisation that uses it holds its own fork**, and its repositories consume that
fork as a git submodule. The same flow serves every library.

## One `.gitmodules` for every organisation: relative URLs

A consumer names the library relatively:

```ini
[submodule "submodules/lib"]
	path = submodules/lib
	url = ../lib.git
```

`../lib.git` in `org-a/app` is `org-a/lib`. In `org-b/app` it is `org-b/lib`. A service fork inherits its parent's
`.gitmodules` and so reaches its own organisation's library fork with no change. Every reader resolves the URL against
the repository's own `owner/name` (`GITHUB_REPOSITORY`) through `.github/scripts/kskill-gitmodules.sh`. That includes
the submodule clone (`kskill-checkout-submodules.sh`, `.github/actions/kskill-submodules`), `bump-lib`,
`bump-lib-flutter` (`kskill-bump-submodule.sh`), the release notice, the repository check and the Renovate plan.
`../lib`, `../lib.git` and `../../owner/lib.git` all work. SSH and HTTPS URLs still work too, but they name one
organisation's copy.

## The update flow: two steps

1. **Parent → forks.** The parent's push to its default branch sends `upstream-updated` to each fork
   (`kskill-sync-upstream.yml`, as before). A library's release sends it once more after the tag exists
   (`kskill-release-please.yml`).
   - The fork's inbox syncs: a fast-forward, or the `chore/sync-upstream` PR when the fork carries commits of its own.
   - In a **library fork** (`role` `library`, inherited from the parent), `Kheona Skill · PR` merges that PR on green
     CI alone, with a merge commit. A blocking review verdict still stops it.
   - The fork of a service or a template keeps the reviewed rules and its releases a person publishes.
2. **Fork → its organisation.** Each push that lands the sync on the fork's default branch runs the fork side of
   `kskill-sync-upstream.yml`. That side runs `.github/actions/kskill-fork-release`; the inbox runs the same action
   when the fork was already in sync.
   - `.github/scripts/kskill-fork-tags.sh` creates each parent release tag (`vX.Y.Z`, `<component>-vX.Y.Z`) whose
     commit is now on the fork's branch and which the fork lacks. It never moves or deletes a tag. A conflicting tag
     is reported, and the run fails after the others are created.
   - For each tag created, `.github/scripts/kskill-notify-release.sh` sends the parent's own notice
     (`workflows.releasePlease.notify`, payload `tag` and `repository` = the fork). It goes to the fork owner's
     repositories only.
   - Their `bump-lib` or `bump-lib-flutter` job then finds the submodule by the fork's URL and its tags. A fork has
     no GitHub releases, so a dispatch without a tag takes the fork's highest release tag.

**A notice never crosses owners.** The parent notifies its own owner's repositories directly and the other
organisations only through their forks. A consumer refuses a notice from a library other than its own submodule
(`bump-lib`).

**A library fork is write-free.** Nobody commits in it. Its only changes are the auto-merged sync and the mirrored
tags. Settings that differ per organisation are Actions variables.

## Broker settings

For each organisation that holds a library fork:

| Setting | Why |
|---|---|
| `shared.<owner>` lists that owner's library fork | its repositories clone the submodule and read its tags |
| `ownOwner` lists the library fork | its release notice: `POST /tokens {"own": true}`, one token for its own owner only (`acrossOwners` also allows it, more broadly) |
| `owners` includes the owner | every token |
| the parent in `acrossOwners` (already, for its forks) | the parent's notices to its forks under other owners |

The fork reads its parent's tags with the parent's read-only token (`/token` with the parent named, which the broker
already allows a fork). `ownOwner` needs the broker at this version or later.
