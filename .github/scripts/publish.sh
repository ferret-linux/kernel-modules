#!/usr/bin/env bash
# ================================================================
#  publish.sh <plan> <rpms> <website>
#
#  Publishes a run's signed builds, <rpms>/<driver>/*.rpm, so that
#  every file the repodata names can be downloaded at any moment:
#
#    1. the new files are uploaded, under names never used before
#    2. the repodata that lists them, and the manifest, are pushed to
#       <website>, a checkout of the website, in one commit
#    3. files replaced over a day ago are deleted
#
#  Prints the drivers that did not build and fails if there are any,
#  after everything else is published. Needs gh (GH_TOKEN),
#  createrepo_c, gpg with the signing key, and GITHUB_REPOSITORY.
# ================================================================
set -euo pipefail
shopt -s inherit_errexit nullglob

(($# == 3)) || { echo "usage: $0 <plan> <rpms> <website>" >&2; exit 2; }
plan="$(realpath "$1")" rpms="$(realpath "$2")" website="$(realpath "$3")"
repo="${GITHUB_REPOSITORY:?}"
release="kmods-rpm"
dir="$website/repo/kmods/x86_64"
kmods="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/kmods.py"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$dir" "$work/repo"

failed="$(python3 "$kmods" finalize --manifest "$dir/manifest.json" --plan "$plan" \
    --rpms "$rpms" --assets "$work/new" --out "$work/manifest.json")"

# ── 1. Upload ─────────────────────────────────────────────────
new=("$work"/new/*.rpm)
if ((${#new[@]})); then
    gh release view "$release" --repo "$repo" > /dev/null 2>&1 \
        || gh release create "$release" --repo "$repo" --title "Kernel modules" \
            --notes "The files behind the reynard-kmods repository. Install them with dnf."
    gh release upload "$release" "${new[@]}" --repo "$repo"

    # ── 2. Repodata and manifest ──────────────────────────────
    mapfile -t listed < <(python3 "$kmods" listed --manifest "$work/manifest.json")
    fetch=()
    for asset in "${listed[@]}"; do
        if [[ -f "$work/new/$asset" ]]; then
            cp "$work/new/$asset" "$work/repo/"
        else
            fetch+=(--pattern "$asset")
        fi
    done
    ((${#fetch[@]} == 0)) || gh release download "$release" --repo "$repo" --dir "$work/repo" "${fetch[@]}"
    for asset in "${listed[@]}"; do
        [[ -f "$work/repo/$asset" ]] || { echo "not in the release: $asset" >&2; exit 1; }
    done
    createrepo_c --baseurl "https://github.com/$repo/releases/download/$release/" "$work/repo"
    gpg --batch --yes --pinentry-mode loopback --armor --detach-sign \
        -o "$work/repo/repodata/repomd.xml.asc" "$work/repo/repodata/repomd.xml"
    gpg --verify "$work/repo/repodata/repomd.xml.asc" "$work/repo/repodata/repomd.xml"

    rm -rf "$dir/repodata"
    cp -R "$work/repo/repodata" "$dir/"
    cp "$work/manifest.json" "$dir/manifest.json"
    git -C "$website" add repo/kmods
    git -C "$website" commit -q -m "repo: update kmods repodata $(date -u '+%Y-%m-%d %H:%M UTC')"
    # reynard-linux/packages pushes to the same repository, other files.
    for try in 1 2 3 4 5; do
        git -C "$website" push -q && break
        ((try < 5)) || { echo "could not push the repodata" >&2; exit 1; }
        git -C "$website" pull -q --rebase
    done
    echo "published:"
    printf '  %s\n' "${new[@]##*/}"

    # ── 3. Prune ──────────────────────────────────────────────
    id="$(gh api "repos/$repo/releases/tags/$release" --jq .id)"
    gh api --paginate "repos/$repo/releases/$id/assets" \
        --jq '.[] | {name, created_at}' | jq -s . > "$work/assets.json"
    python3 "$kmods" prune --manifest "$dir/manifest.json" --assets "$work/assets.json" > "$work/prune"
    while IFS= read -r asset; do
        echo "deleting $asset"
        gh release delete-asset "$release" "$asset" --repo "$repo" --yes
    done < "$work/prune"
fi

if [[ -n "$failed" ]]; then
    echo "::error::these drivers failed to build and keep their previous version: $failed"
    exit 1
fi
