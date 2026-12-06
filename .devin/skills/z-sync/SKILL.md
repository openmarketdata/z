---
name: z-sync
description: Update z (patched peachq build) against moving upstreams — check HEAD drift, prune upstreamed patches, rebase the series, run rayforce sync waves, rebuild and verify
---

# z-sync — keeping z current against peachq and rayforce

z = peachq (pinned in `heads.lock`) + `patches/` + `make` (binary `z`).
Two upstreams move independently; this skill is the full update protocol.
Deep background (fork boundaries, patch inventory, hazards) is in AGENTS.md
at the repo root — read it before any non-trivial step.

## The three scripts

| script | mutates | job |
|---|---|---|
| `check.sh` | nothing (throwaway worktree) | clone/fetch sibling upstreams (`../peachq`, `../rayforce`), report HEAD drift vs heads.lock, flag patches already upstreamed (reverse-apply test — full landings only; partial absorption surfaces as an am conflict), dry-run `git am --3way` of the series |
| `update.sh` | workdir (default `../z-build`), `patches/`, `heads.lock` | rebase series onto new peachq HEAD, auto-drop upstreamed patches (`--empty=drop`), re-export patches, bump the peachq lock line, rebuild + smoke test |
| `apply.sh` | workdir | clean build from the pinned HEAD + series; use after any lock/patch change and for fresh machines |
| `verify.sh` | nothing | post-build gate: smoke + banner + heap-aging RSS check (hard fails), probes.txt vs `kq` (informational). REF_BIN/REF_QHOME override the reference engine |
| `gen-syncmap.sh` | `sync.map` | regenerate per-file rayforce dispositions (adopted/merged/blocked/reverted/diverged/local/absent) — run after every wave is folded into patches/ and the rayforce lock is bumped |

## Routine update (new peachq release tag)

1. `./check.sh` — see drift, upstreamed patches, and whether the series applies.
2. Clean apply → `./update.sh`, then commit this repo (patches + lock change).
3. Conflict → `./update.sh` stops at the failing patch in the workdir:
   resolve there (AGENTS.md "Semantic fork lines" decides who wins),
   `git am --continue` (repeat), then `RESUME=1 ./update.sh`, then commit.
4. Always verify before committing: `./verify.sh` — smoke, banner, and the
   heap-aging check must pass; probe diffs are informational.

## rayforce wave (rayforce moved — manual, judgment required)

rayforce is tracked by RELEASE TAGS (vX.Y.Z on master), not dev churn:
check.sh reports a NEW RELEASE when a tag newer than the locked one
exists, and does NOT act on it. A wave means grafting that release's
progress into shared `src/` files on the z branch of the workdir —
use `<tag>^{commit}` as "theirs".

**Start from `sync.map`** — it encodes each shared file's prior state and
cuts the wave to the files that actually need work:

| disposition | wave action |
|---|---|
| `adopted@SHA` | blob-identical to upstream@SHA — if the tag changed it, take theirs wholesale |
| `merged@SHA` | `git merge-file -p ours <blob@SHA> theirs > merged` — base is known, no search |
| `blocked` | upstream includes an absent header — expect to revert; only merge if that subsystem has since been ported |
| `reverted`/`diverged` | diverged needs the minimal-diff base search or a fork ruling; reverted was deliberately kept — skip unless revisiting |
| `absent`/`local` | ignore — not in the shared set |

Then the mechanics (full detail in AGENTS.md):

1. Work in the workdir on branch `z` (all patches applied).
2. `git merge-file -p ours base theirs > merged` — NEVER the in-place form
   inside loops (silent truncation hazard).
3. Translate `RAY_U8` → `RAY_BYTE_ONLY` in adopted upstream code.
4. Conflicts: peachq/z side wins semantic forks, upstream wins additions.
5. HAZARD: merged headers that compile but drop decls/struct fields the
   z side still uses — diff symbol sets after every header merge.
6. Commit the wave on z, `RESUME=1 ./update.sh` to fold it into patches/,
   hand-edit the rayforce line in heads.lock — new synced sha AND the new
   `tag:vX.Y.Z` ref.
7. `./gen-syncmap.sh` to regenerate sync.map against the new lock, then
   commit (patches + lock + map together).

## Invariants (do not break)

- heads.lock format: `<name> <sha> <url> <ref>` where ref is
  `tag:<release-tag>` for BOTH upstreams — peachq tags dated builds
  (v0.92.20261125), rayforce tags releases on master (v3.5.0; dev churn
  is deliberately ignored). The peachq sha is the exact `git am` base;
  the rayforce sha is the exact synced commit (it may sit a few dev
  commits past the tag — the tag is the release it corresponds to).
  The ref must name what the sha actually is.
- Banner = `z <pq-tag>+<rf-tag>` via `-DZ_TAGS` (`make Z_PQ_TAG=…
  Z_RF_TAG=…`; scripts feed it from heads.lock, bare make → `z
  local+local`). verify.sh fails if the banner doesn't match the lock.
- patches/ must always apply clean on the locked peachq sha — that is the
  contract apply.sh relies on. update.sh re-exports from scratch, so
  never hand-edit a patch file; fix in the workdir and re-export.
- Sibling clones `../peachq`, `../rayforce` are pristine mirrors: fetch,
  never commit there. The workdir `../z-build` is disposable.
- The eager-madvise patch (`*-mem-release-freed-pages-*.patch`) is
  intentionally superseded by the aged-model patch
  (`*-aged-budget*.patch`): kept as history. If upstream peachq ever
  adopts either, the reverse-apply check will flag them for dropping.
  Refer to patches by SUBJECT, never ordinal — `--empty=drop` pruning
  renumbers the series.
- The identity for workdir commits is `z-build <z@localhost>` (scripts
  set it per-command; repo git config stays untouched).

## Verification

Run `./verify.sh [path-to-z]` after any change. Hard gates: smoke
(`sum til 10`=45), banner (`z <ver> <date>`, no peachq.org), heap aging
(2GB alloc+free: RSS plateau through early `.Q.gc[]` passes, drop by the
last — peak ≥1.4GB, plateau ≥1GB, final ≤600MB). Informational: every
`probes.txt` line run under z and `kq` — diffs are reported for review,
not failed (legitimate fork semantics differ: error texts, type codes,
table display format).

Page-cache check remains manual: run an ETL/large read with default env;
`Cached` in /proc/meminfo must stay flat (RAY_FADV_DONTNEED on by
default). `=0` tracks rd+wr bytes — that's the off behavior, not a bug.
