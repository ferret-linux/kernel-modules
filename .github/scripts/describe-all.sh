#!/usr/bin/env bash
# ================================================================
#  describe-all.sh <out>
#
#  Describes every recipe into <out>/<driver>.tsv, JOBS (4) at a time.
#  One that fails is tried twice more, RETRY_AFTER (60) seconds apart:
#  it is mostly a server that is away for a moment. One that still
#  fails has no .tsv, and kmods.py then leaves that driver as it is.
# ================================================================
set -euo pipefail

out="${1:?usage: $0 <out>}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
drivers=()
for recipe in "$here"/../../*/build.sh; do
    recipe="${recipe%/build.sh}"
    drivers+=("${recipe##*/}")
done

describe() {
    if "$here/run-recipe.sh" describe "$1" "$out" > "$out/$1.log" 2>&1; then
        echo "described $1"
    else
        echo "could not describe $1:" >&2
        tail -20 "$out/$1.log" | sed 's/^/    /' >&2
        rm -f "$out/$1.tsv"
    fi
}
export -f describe
export here out

for try in 1 2 3; do
    missing=()
    for driver in "${drivers[@]}"; do
        [[ -s "$out/$driver.tsv" ]] || missing+=("$driver")
    done
    ((${#missing[@]})) || exit 0
    ((try == 1)) || sleep "${RETRY_AFTER:-60}"
    # shellcheck disable=SC2016 # $1 is the inner bash's
    printf '%s\n' "${missing[@]}" | xargs -P "${JOBS:-4}" -I{} bash -c 'describe "$1"' _ {}
done
