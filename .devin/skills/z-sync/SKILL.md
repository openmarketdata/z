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
| `check.sh` | nothing (throwaway worktree) | clone/fetch sibling upstreams (`../peachq`, `../rayforce`), report HEAD drift vs heads.lock, flag patches already upstreamed (reverse-apply test), dry-run `git am --3way` of the series |
| `update.sh` | workdir (default `../z-build`), `patches/`, `heads.lock` | rebase series onto new peachq HEAD, auto-drop upstreamed patches (`--empty=drop`), re-export patches, bump the peachq lock line, rebuild + smoke test |
| `apply.sh` | workdir | clean build from the pinned HEAD + series; use after any lock/patch change and for fresh machines |

## Routine update (peachq moved)

1. `./check.sh` — see drift, upstreamed patches, and whether the series applies.
2. Clean apply → `./update.sh`, then commit this repo (patches + lock change).
3. Conflict → `./update.sh` stops at the failing patch in the workdir:
   resolve there (AGENTS.md "Semantic fork lines" decides who wins),
   `git am --continue` (repeat), then `RESUME=1 ./update.sh`, then commit.
4. Always verify before committing: build green, `echo 'sum til 10' | ./z -q`
   → 45, banner via `printf '\\\\\n' | script -qc './z' /dev/null | grep '^z '`.

## rayforce wave (rayforce moved — manual, judgment required)

rayforce is tracked by RELEASE TAGS (vX.Y.Z on master), not dev churn:
check.sh reports a NEW RELEASE when a tag newer than the locked one
exists, and does NOT act on it. A wave means grafting that release's
progress into shared `src/` files on the z branch of the workdir —
use `<tag>^{commit}` as "theirs". Protocol (full mechanics in AGENTS.md):

1. Work in the workdir on branch `z` (all patches applied).
2. Per shared file: base = rayforce commit whose blob minimally diffs the
   current copy; `git merge-file -p ours base theirs > merged` (NEVER the
   in-place form inside loops — silent truncation hazard).
3. Translate `RAY_U8` → `RAY_BYTE_ONLY` in adopted upstream code.
4. Conflicts: peachq/z side wins semantic forks, upstream wins additions.
5. Build-triage: revert files needing upstream-only subsystems (enccol/
   colbind/colrange, qstats, io/ layer, read_budget, walkmemo.c, xport).
6. HAZARD: merged headers that compile but drop decls/struct fields the
   z side still uses — diff symbol sets after every header merge.
7. Commit the wave on z, `RESUME=1 ./update.sh` to fold it into patches/,
   hand-edit the rayforce line in heads.lock — new synced sha AND the new
   `tag:vX.Y.Z` ref — then commit.

## Invariants (do not break)

- heads.lock format: `<name> <sha> <url> <ref>` where ref is a branch
  name (peachq: main) or `tag:vX.Y.Z` (rayforce: releases are tagged on
  master; dev is churn we deliberately ignore). The peachq sha is the
  exact `git am` base; the rayforce sha is the exact synced commit (it
  may sit a few dev commits past the tag — the tag is the release it
  corresponds to).
- patches/ must always apply clean on the locked peachq sha — that is the
  contract apply.sh relies on. update.sh re-exports from scratch, so
  never hand-edit a patch file; fix in the workdir and re-export.
- Sibling clones `../peachq`, `../rayforce` are pristine mirrors: fetch,
  never commit there. The workdir `../z-build` is disposable.
- Patch 0001 (eager madvise) is intentionally superseded by 0014 (aged
  model): kept as history. If upstream peachq ever adopts either, the
  reverse-apply check will flag them for dropping.
- The identity for workdir commits is `z-build <z@localhost>` (scripts
  set it per-command; repo git config stays untouched).

## Memory verification (after heap-touching changes)

- Aging: alloc+free ~2GB, then `.Q.gc[]` ×4 — RSS must HOLD through
  gc1–3 and DROP at gc4 (RAY_FREE_AGE_RELEASE=3).
- Page cache: run an ETL/large read with default env; `Cached` in
  /proc/meminfo must stay flat (RAY_FADV_DONTNEED on by default).
  With `RAY_FADV_DONTNEED=0` it tracks rd+wr bytes — that's the off
  behavior, not a bug.
