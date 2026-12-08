# z — patched peachq build

z = peachq (pinned in `heads.lock`) + `patches/` applied in order, built with
`make` (Q_TARGET=z). `check.sh` validates (read-only: HEAD drift, upstreamed
patches, apply dry-run); `apply.sh` does clone→am→build→smoke-test;
`update.sh` rebases the series onto a newer peachq HEAD and re-exports it;
`verify.sh` is the post-build gate (smoke, banner, heap aging, probes);
`gen-syncmap.sh` regenerates `sync.map` (per-file sync dispositions).
The update protocol is the `z-sync` skill (.devin/skills/z-sync/SKILL.md) —
start there; this file holds the deep background it references.

## Layout

- `heads.lock` — `<name> <sha> <url> <ref>` per upstream; BOTH upstreams
  track release tags (`tag:vX.Y[.Z...]`): peachq tags dated builds
  (v0.92.20261125), rayforce tags releases on master (v3.5.0; dev is churn
  we ignore). The sha column is still the exact pin — peachq's is the
  `git am` base, rayforce's the synced commit. check.sh flags a NEW
  RELEASE when a newer strict tag exists; update.sh rebases onto it.
  check.sh maintains pristine sibling clones ../peachq and ../rayforce
  (fetch only, never committed to).
- `patches/` — the series, re-exported by update.sh after every rebase;
  patch NUMBERS are not stable (`--empty=drop` renumbers), refer to
  patches by subject. Currently: memory release, rayforce sync waves,
  RAY_FADV_DONTNEED, aged/budgeted heap release, branding (`z` binary,
  de-branded banner), .Q.l + .Q.view.
- `sync.map` — generated (gen-syncmap.sh), never hand-edited. Per-src-file
  disposition vs the locked rayforce sha: adopted/merged (wave base =
  blob@locked-sha), blocked (upstream needs absent headers → revert
  again), reverted/diverged (needs base search or fork ruling),
  absent/local (outside the shared set).
- `probes.txt` — kdb+ changelog-derived behavioral probes (from
  ../k/tests/README.txt extraction); verify.sh diffs z vs kq on each.
- Workdir (default `../z-build`) is a peachq clone with branch `z`; it is
  disposable — everything durable lives here.

## Iteration loops

**peachq released** (a new tag; the common case): `./update.sh`. It
git-am --3way's the series onto the newest release tag; conflicts stop
at the failing patch — resolve in the workdir, `git am --continue`, then
`RESUME=1 ./update.sh`. The series is re-exported from scratch, so
resolved conflicts are baked into the regenerated patches (the series
stays apply-clean against the new pin). heads.lock gets the new sha AND
the new `tag:` ref — the ref must match what the sha actually is (on
RESUME the merge-base can sit on an older tag than the newest).

**rayforce moved** (a sync wave): manual, per-file 3-way merge in the
workdir on branch `z`, then `RESUME=1 ./update.sh` to fold the wave commit
into the series, hand-edit the rayforce line in heads.lock, and rerun
`./gen-syncmap.sh`. Plan the wave from `sync.map` first — merged/adopted
files have a known base (blob@locked-sha); blocked files will revert;
only diverged files need the search below. Mechanics:

1. Per shared file lacking a known base, base = the rayforce commit whose
   blob has minimal diff
   to the peachq copy (`git -C rayforce log --follow -- src/F`, then diff
   each historical blob; cache the result — it only changes when peachq
   touches the file).
2. `git merge-file -p ours.c base.c theirs.c > merged.c` — ALWAYS the `-p`
   form; the in-place form fails silently inside `while read` loops (stdin
   consumption), which once produced 0-byte files (ops.h truncation).
3. Conflicts: peachq side wins semantic forks, upstream side wins pure
   additions. Translate upstream type codes: `RAY_U8` → `RAY_BYTE_ONLY`
   (peachq poisons RAY_U8; same byte semantic, different enum value).
4. Build-triage: revert any file that needs upstream-only subsystems
   (enccol/colbind/colrange/colgather enc-column model, qstats, io/ layer,
   read_budget, ray_col_meta_t, walkmemo.c, xport/poll redesign). These
   are the multi-week port, not a sync.
5. HAZARD — Frankenstein merges that compile: a merged header can silently
   drop peachq decls/struct fields upstream deleted (runtime.h lost
   ray_vm_t.err/mem_budget; env.h widened ray_env_scope_bind). After any
   header merge, diff the symbol set against the pre-merge file.

## Semantic fork lines (peachq side always wins these)

kdb type numbering (RAY_BYTE_ONLY=4 vs upstream RAY_U8=2, RAY_TYPE_COUNT 22
vs 17), live-infinity floats (only NaN is null), `-u`/`-b` IPC flags vs
upstream `-U`, RAY_TEMPORAL32/64_CASES, RAY_LIST_MAPMARK "kxn" aux mark,
kdb g/p attrs, the `peach` pool model, poll.c `.blocked` auth.

## What the patches carry (beyond the sync waves)

- **RAY_FADV_DONTNEED** (default ON, `=0` disables): posix_fadvise(DONTNEED)
  on each consumed read range (io_local_read, q_io_read_fd) and, for spans
  >= 8MB, sync_file_range(WAIT_BEFORE|WRITE|WAIT_AFTER)+DONTNEED after
  q_io_fwrite/q_io_write_fd. Splayed reads (q_io_pread) deliberately not
  covered — those want cache. Why: on WSL2 the guest never feels reclaim
  pressure; measured — cache tracks rd+wr bytes 1:1 without it (crashed the
  host), stays flat with it. kdb+/kdb-x/lq all lack this (strace-verified:
  only WILLNEED/SEQUENTIAL prefetch hints).
- **Aged/budgeted heap release** (upstream rayforce design): blk->attrs on
  free blocks counts GC pass-5 visits; release after 3 visits; incremental
  (heap,order) cursor, 2048 visits / 64 releases per pass. Replaced the
  earlier eager MADV_DONTNEED-at-coalesce (patch 0001 introduces eager,
  0014 replaces it — kept as two patches so the series mirrors history).
- **Branding** (0015 + 0017): Q_TARGET=z; banner `z <pq-tag>+<rf-tag>`
  (tty only) — e.g. `z 0.92.20261125+3.5.0`. Fed by -DZ_TAGS scoped to
  qmain.o via `make Z_PQ_TAG=… Z_RF_TAG=…` (apply.sh/update.sh read them
  from heads.lock; bare make prints `z local+local`).
  `\l pq` stdlib and .pq namespaces are functional naming, untouched.

## Build & verify

    ./apply.sh              # full pipeline into ../z-build
    ./verify.sh             # smoke + banner + heap aging + probes.txt vs kq

verify.sh hard-fails on: smoke regressions, a banner that doesn't equal
`z <pq-tag>+<rf-tag>` from heads.lock, and heap-aging violations (2GB
alloc+free must plateau through early .Q.gc[] passes then drop —
RAY_FREE_AGE_RELEASE=3). Probe diffs vs kq are informational
(legitimate fork semantics differ).
