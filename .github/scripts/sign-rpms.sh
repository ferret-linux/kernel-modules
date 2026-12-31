#!/usr/bin/env bash
# ================================================================
#  sign-rpms.sh <dir>
#
#  Signs every RPM under <dir> with RPM_GPG_PRIVATE_KEY, in a
#  container. CONTAINER overrides docker, SIGNER the key's name.
# ================================================================
set -euo pipefail

dir="$(cd "${1:?usage: $0 <dir>}" && pwd)"
: "${RPM_GPG_PRIVATE_KEY:?}"
export RPM_GPG_PRIVATE_KEY SIGNER="${SIGNER:-Ferret Linux Repository}"
# shellcheck disable=SC2016 # expands inside the container
"${CONTAINER:-docker}" run --rm --security-opt label=disable \
    -e RPM_GPG_PRIVATE_KEY -e SIGNER -v "$dir:/rpms" quay.io/fedora/fedora:latest bash -c '
    set -euo pipefail
    dnf install -y -q rpm-sign > /dev/null
    printf "%s\n" "$RPM_GPG_PRIVATE_KEY" | gpg --batch --import
    # A vendor RPM may carry a legacy signature that rpm --addsign
    # refuses to coexist with: strip first, then sign with our key.
    while IFS= read -r -d "" rpm; do
        rpm --delsign "$rpm" > /dev/null 2>&1 || true
        rpm --addsign --define "_gpg_name $SIGNER" "$rpm" > /dev/null
        rpm -qp --qf "%{NAME} %{OPENPGP:pgpsig}\n" "$rpm" 2> /dev/null
    done < <(find /rpms -name "*.rpm" -print0 | sort -z)
'
