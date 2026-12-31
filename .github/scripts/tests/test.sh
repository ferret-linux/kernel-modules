#!/usr/bin/env bash
# Runs every test in a container with the tools they need. CONTAINER
# overrides docker.
set -euo pipefail
scripts="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
"${CONTAINER:-docker}" run --rm --security-opt label=disable -v "$scripts:/scripts:ro" \
    -e PYTHONDONTWRITEBYTECODE=1 quay.io/fedora/fedora:latest bash -c '
    set -e
    dnf install -y -q --setopt=install_weak_deps=False \
        createrepo_c rpm-build gnupg2 jq git-core zstd python3 > /dev/null
    python3 -m unittest discover -s /scripts -p "test_*.py"
    bash /scripts/tests/publish-test.sh'
