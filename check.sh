#!/usr/bin/env bash
# Read-only health check: sync sibling upstream clones, compare HEADs to
# heads.lock, and validate the patch series against the new peachq HEAD.
#
#   ./check.sh
#
# - Clones/fetches each heads.lock upstream as a SIBLING of this repo
#   (../peachq, ../rayforce). Existing clones are fetched, never mutated.
# - Reports HEAD drift per upstream (lock sha vs origin/<branch>).
# - For each patch: reverse-apply test against the new peachq HEAD —
#   success means the content is ALREADY UPSTREAM and the patch can drop.
#   Note: only FULLY-landed patches are flagged; a partially absorbed
#   patch passes this check and surfaces later as an am conflict.
# - Dry-runs `git am --3way` of the whole series in a throwaway worktree
#   and reports the first conflicting patch, if any.
#
# Exit 0 = everything applies (possibly with drift to record via update.sh);
# exit 1 = conflicts need manual resolution (run update.sh and resolve).
set -euo pipefail
cd "$(dirname "$0")"
Z=$PWD
PARENT=$(dirname "$Z")
rc=0

echo "== upstream heads =="
while read -r name sha url ref; do
    [[ -z "$name" || "$name" == \#* ]] && continue
    dir="$PARENT/$name"
    if [[ ! -d "$dir/.git" ]]; then
        git clone "$url" "$dir"
    else
        git -C "$dir" fetch origin --tags --quiet
    fi
    if [[ "$ref" == tag:* ]]; then
        # Release-tag tracking: drift = a newer vX.Y.Z release exists.
        locked="${ref#tag:}"
        # strict vX.Y.Z only — prerelease tags (v4.0.0-rc1) sort highest
        # under -v:refname and would false-positive a NEW RELEASE
        newest=$(git -C "$dir" tag -l 'v[0-9]*.[0-9]*.[0-9]*' --sort=-v:refname | head -1)
        if [[ "$newest" == "$locked" ]]; then
            echo "$name: up to date (release $locked; synced sha $sha)"
        else
            n=$(git -C "$dir" rev-list --count "$sha..$newest^{commit}" 2>/dev/null || echo '?')
            echo "$name: NEW RELEASE $locked -> $newest (+$n commits past synced sha)"
        fi
    else
        new=$(git -C "$dir" rev-parse "origin/$ref")
        if [[ "$new" == "$sha" ]]; then
            echo "$name: up to date ($sha)"
        else
            n=$(git -C "$dir" rev-list --count "$sha..$new" 2>/dev/null || echo '?')
            echo "$name: DRIFT $sha -> $new (+$n commits on $ref)"
        fi
    fi
done < heads.lock

read -r _ _ _ PQ_BRANCH < <(grep '^peachq ' heads.lock)
PQ="$PARENT/peachq"
NEW=$(git -C "$PQ" rev-parse "origin/$PQ_BRANCH")
TMP=$(mktemp -d /tmp/z-check.XXXXXX)
git -C "$PQ" worktree add --detach "$TMP" "$NEW" --quiet
trap 'git -C "$PQ" worktree remove --force "$TMP" 2>/dev/null' EXIT

echo "== already-upstream check (vs peachq $NEW) =="
any_upstreamed=0
for p in "$Z"/patches/*.patch; do
    if git -C "$TMP" apply --check --reverse "$p" 2>/dev/null; then
        echo "UPSTREAMED: $(basename "$p") — content already in upstream; update.sh will drop it"
        any_upstreamed=1
    fi
done
[[ $any_upstreamed == 0 ]] && echo "none"

echo "== apply check (git am --3way dry run) =="
if git -C "$TMP" -c user.name=z -c user.email=z@localhost \
       am --3way --empty=drop "$Z"/patches/*.patch >/dev/null 2>&1; then
    echo "OK: full series applies on $NEW"
    echo "next: ./update.sh   (records the new HEAD, re-exports patches, rebuilds)"
else
    echo "CONFLICT: first failing patch:"
    git -C "$TMP" am --show-current-patch=raw 2>/dev/null | sed -n '4p'
    git -C "$TMP" am --abort 2>/dev/null || true
    echo "next: ./update.sh — it stops at this patch; resolve in the workdir,"
    echo "      git am --continue, then RESUME=1 ./update.sh"
    rc=1
fi
exit $rc
