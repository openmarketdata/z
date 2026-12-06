#!/usr/bin/env bash
# Rebase the patch series onto a newer peachq HEAD and regenerate patches/.
#
#   ./update.sh [workdir]       default workdir: ../z-build
#
# Flow: fetch peachq, start from origin/main, git am the current series
# (3-way). On conflict, git am stops — resolve in the workdir, `git am
# --continue`, then rerun this script with RESUME=1 to just re-export.
# On success: re-export patches/, update heads.lock's peachq line, and
# rebuild + smoke test. Commit the z repo afterwards to record the step.
#
# The rayforce line in heads.lock is NOT advanced here: pulling new
# rayforce progress is the manual per-file 3-way merge documented in
# AGENTS.md (it needs judgment about semantic forks). After such a sync
# wave, commit it on the z branch of the workdir and rerun with RESUME=1
# to fold it into the series, then update the rayforce line by hand.
set -euo pipefail
cd "$(dirname "$0")"
Z="$PWD"

WORK="${1:-../z-build}"
read -r _ _ PQ_URL PQ_REF < <(grep '^peachq ' heads.lock)

if [[ ! -d "$WORK/.git" ]]; then
    git clone "$PQ_URL" "$WORK"
fi
cd "$WORK"
git fetch origin --tags

# Resolve the update target: tag refs track the newest strict release
# (digits/dots only — excludes -rc), branch refs track origin/<branch>.
latest_tag() { git tag -l 'v*' | grep -E '^v[0-9]+(\.[0-9]+)*$' | sort -V | tail -1; }
if [[ "$PQ_REF" == tag:* ]]; then
    TARGET="$(latest_tag)^{commit}"
else
    TARGET="origin/$PQ_REF"
fi

if [[ "${RESUME:-0}" != 1 ]]; then
    NEW_SHA=$(git rev-parse "$TARGET")
    git checkout -B z "$NEW_SHA"
    # --empty=drop: a patch whose content already landed upstream becomes an
    # empty commit under --3way; drop it so the series self-prunes.
    git -c user.name="z-build" -c user.email="z@localhost" \
        am --3way --empty=drop "$Z"/patches/*.patch || {
        echo "CONFLICT: resolve in $WORK, 'git am --continue' (repeat as"
        echo "needed), then: RESUME=1 $Z/update.sh $WORK"
        exit 1
    }
else
    NEW_SHA=$(git merge-base z "$TARGET")
fi

# The lock ref must name what NEW_SHA actually is (RESUME merge-base can
# sit on an older tag than the newest we targeted).
if [[ "$PQ_REF" == tag:* ]]; then
    NEW_REF="tag:$(git describe --tags --exact-match "$NEW_SHA" 2>/dev/null || latest_tag)"
else
    NEW_REF="$PQ_REF"
fi

# Re-export the series from the pinned base to z HEAD.
rm -f "$Z"/patches/*.patch
git format-patch "$NEW_SHA"..z -o "$Z"/patches >/dev/null

sed -i -E "s|^peachq [0-9a-f]+ ([^ ]+) [^ ]+|peachq $NEW_SHA \1 $NEW_REF|" "$Z"/heads.lock

# Banner tags come from heads.lock (strip 'tag:'/'v').
read -r _ _ _ RF_REF < <(grep '^rayforce ' "$Z"/heads.lock)
tagof() { local r="${1#tag:}"; echo "${r#v}"; }
make -j"$(nproc)" Z_PQ_TAG="$(tagof "$NEW_REF")" Z_RF_TAG="$(tagof "$RF_REF")"
echo 'sum til 10' | ./z -q | grep -qx 45 || { echo "smoke test FAILED"; exit 1; }
echo "OK: series rebased onto $NEW_SHA, patches/ regenerated, build green."
echo "Now: cd $Z && git add -A && git commit"
