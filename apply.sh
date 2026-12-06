#!/usr/bin/env bash
# Build z: clone peachq at the pinned HEAD, apply the patch series, make.
#
#   ./apply.sh [workdir]        default workdir: ../z-build
#
# Reads heads.lock for the pinned peachq commit the patches were generated
# against. The result is a `z` branch in the peachq clone and a built ./z
# binary. Idempotent: an existing clone is reset to the pinned commit.
set -euo pipefail
cd "$(dirname "$0")"

WORK="${1:-../z-build}"
read -r _ PQ_SHA PQ_URL PQ_REF < <(grep '^peachq ' heads.lock)
read -r _ _ _ RF_REF < <(grep '^rayforce ' heads.lock)
tagof() { local r="${1#tag:}"; echo "${r#v}"; }

if [[ ! -d "$WORK/.git" ]]; then
    git clone "$PQ_URL" "$WORK"
fi
cd "$WORK"
git fetch origin
git am --abort 2>/dev/null || true   # clear any mid-series state from a failed run
git checkout -B z "$PQ_SHA"

git -c user.name="z-build" -c user.email="z@localhost" \
    am "$OLDPWD"/patches/*.patch

make -j"$(nproc)" Z_PQ_TAG="$(tagof "$PQ_REF")" Z_RF_TAG="$(tagof "$RF_REF")"

echo 'sum til 10' | ./z -q | grep -qx 45 || { echo "smoke test FAILED"; exit 1; }
echo "OK: $(pwd)/z built and smoke-tested ($(ls -la z | awk '{print $5}') bytes)"
