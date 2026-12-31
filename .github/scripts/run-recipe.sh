#!/usr/bin/env bash
# ================================================================
#  run-recipe.sh describe|build <driver> <out>
#
#  Runs one recipe in a fresh container, the same way to describe and
#  to build. describe writes <out>/<driver>.tsv, build writes the RPMs
#  to <out>, and their names to <out>/names.
#
#  BUILD_IMAGE is the image the modules are for. A run names it by
#  digest, so everything in it is for one kernel. Only a build gets
#  REYNARD_SB_KEY, which signs the modules. CONTAINER overrides docker.
# ================================================================
set -euo pipefail

usage="usage: $0 describe|build <driver> <out>"
mode="${1:?$usage}" driver="${2:?$usage}" out="${3:?$usage}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
image="${BUILD_IMAGE:-quay.io/fedora/fedora-bootc:latest}"
[[ -f "$root/$driver/build.sh" ]] || { echo "no recipe: $driver/build.sh" >&2; exit 2; }
mkdir -p "$out"
out="$(cd "$out" && pwd)"

args=(--rm --security-opt label=disable
    -v "$root/$driver:/kernel-modules/$driver:ro"
    -v "$root/.github/scripts/lib.sh:/lib.sh:ro" -e KMODS_LIB=/lib.sh)
case "$mode" in
    describe)
        work="$(mktemp -d)"
        trap 'rm -rf "$work"' EXIT
        args+=(-v "$work:/describe" -e DESCRIBE_OUT=/describe/out)
        ;;
    build)
        args+=(-v "$out:/output" -v "$root/mok-file/reynard-sb.der:/reynard-sb.der:ro"
            -e REYNARD_SB_KEY)
        ;;
    *) echo "$usage" >&2; exit 2 ;;
esac

# A build ends with the names of its packages, for kmods.py to check
# against the description.
# shellcheck disable=SC2016 # expands inside the container
"${CONTAINER:-docker}" run "${args[@]}" "$image" bash -c '
    set -e
    # A mirror that stalls must not hold up a run that only looks.
    limit=0; [[ "$2" == "build" ]] || limit=600
    timeout "$limit" bash "/kernel-modules/$1/build.sh" "$2"
    [[ "$2" == "describe" ]] || rpm -qp --qf "%{NAME}\n" /output/*.rpm > /output/names
' _ "$driver" "$mode"

if [[ "$mode" == "describe" ]]; then
    # The recipe with the files beside it, and the certificate the
    # modules are signed for.
    recipe="$(cd "$root" && find "$driver" mok-file -type f -print0 | LC_ALL=C sort -z \
        | xargs -0 sha256sum | sha256sum | cut -d' ' -f1)"
    { printf 'recipe\t%s\n' "$recipe"; cat "$work/out"; } > "$out/$driver.tsv"
fi
