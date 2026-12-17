#!/usr/bin/env bash
# ================================================================
#  hid-tmff2 — kmod build script
#  Thrustmaster force feedback (T300RS, T248, TX, TS-XW, TS-PC)
#  Built from upstream source with hid-tmff2/hid-tmff2.spec (this replaced Terra's
#  akmod and keeps its package names). Everything below the settings
#  block is identical in every module built this way.
# ================================================================

# ── Module settings ───────────────────────────────────────────
# Upstream's one release (0.83) is far behind its fixes: build HEAD, as Terra did.
KMOD="hid-tmff2"
UPSTREAM="https://github.com/Kimplul/hid-tmff2"
SOURCE_MODE="snapshot"           # tag | snapshot
SNAPSHOT_BASE=""          # version base when upstream has no version tag
GIT_SUBMODULES="yes"
MODULES=(hid-tmff-new hid-tminit-new usb-tminit-new)        # .ko files the kmod RPM must contain, signed
EXTRA_BUILD_DEPS=()

set -Eeuo pipefail

# ── Styling ───────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; MAGENTA='\033[0;35m'; BOLD='\033[1m'; NC='\033[0m'

say()  { printf "$@"; printf '\n'; }
info() { say "${CYAN}◈${NC}  $*"; }
ok()   { say "${GREEN}◆${NC}  $*"; }
warn() { say "${YELLOW}◇${NC}  $*"; }
fail() { say "${RED}⦻${NC}  $*" >&2; exit 1; }

say ""
say "${MAGENTA}${BOLD}  ◈  ${KMOD} kmod build${NC}"
say ""

# ── Paths ─────────────────────────────────────────────────────
BUILDROOT="/kernel-modules/rpmbuild"
SIGNDIR="/tmp/ferret-sign"
SRC="${BUILDROOT}/BUILD/${KMOD}-src"

# No package upgrades in this buildroot: the module must be built for
# the kernel in the base image, which is the kernel the images ship.

# ── Detect kernel version ─────────────────────────────────────
info "Detecting latest kernel version..."
KERNEL_VERSION="$(rpm -q kernel \
    --queryformat '%{VERSION}-%{RELEASE}.%{ARCH}\n' \
    | sort -V | tail -1)"
[[ -n "$KERNEL_VERSION" ]] || fail "Could not detect kernel version"
ok "Kernel version: ${KERNEL_VERSION}"

# ── Install build dependencies ────────────────────────────────
info "Installing build dependencies..."
dnf install -y --setopt=install_weak_deps=False \
    kernel-devel-matched-"${KERNEL_VERSION}" \
    gcc make rpm-build git cpio kmod systemd-rpm-macros \
    "${EXTRA_BUILD_DEPS[@]}"
ok "Build dependencies installed"

mkdir -p "${BUILDROOT}"/{BUILD,RPMS,SOURCES,SPECS,SRPMS}

# ── Fetch source and work out the version ─────────────────────
# tag:      the highest version tag, e.g. v0.15.4 -> 0.15.4
# snapshot: the default branch's HEAD, versioned like Fedora snapshots
#           (and like Terra did): <last tag>^<commit date>git.<sha>
if [[ "${SOURCE_MODE}" == "tag" ]]; then
    # The highest plain version tag (v1.2.3 or 1.2.3, no pre-release):
    # some projects tag releases without publishing GitHub releases.
    TAG="$(git ls-remote --tags --refs "${UPSTREAM}.git" | sed 's#.*refs/tags/##' \
        | grep -E '^v?[0-9]+(\.[0-9]+)*$' | sort -V | tail -1 || true)"
    [[ -n "$TAG" ]] || fail "Could not find a version tag of ${KMOD}"
    info "Cloning ${KMOD} ${TAG}..."
    git clone --depth=1 --branch "${TAG}" "${UPSTREAM}.git" "${SRC}"
    VERSION="$(echo "${TAG#v}" | tr '-' '~')"
else
    info "Cloning ${KMOD} default branch..."
    git clone --depth=1 "${UPSTREAM}.git" "${SRC}"
    BASE="$(git ls-remote --tags --refs "${UPSTREAM}.git" | sed 's#.*refs/tags/##' \
        | grep -E '^v?[0-9]+(\.[0-9]+)*$' | sort -V | tail -1 || true)"
    BASE="${BASE#v}"
    BASE="${BASE:-${SNAPSHOT_BASE:?no version tag upstream and no SNAPSHOT_BASE}}"
    SHA="$(git -C "${SRC}" rev-parse --short=7 HEAD)"
    DATE="$(TZ=UTC git -C "${SRC}" log -1 --format=%cd --date=format-local:%Y%m%d)"
    VERSION="${BASE}^${DATE}git.${SHA}"
fi
if [[ "${GIT_SUBMODULES}" == "yes" ]]; then
    git -C "${SRC}" submodule update --init --depth=1 --recursive
fi
ok "${KMOD} version: ${VERSION}"

tar -czf "${BUILDROOT}/SOURCES/${KMOD}-src.tar.gz" --exclude=.git \
    -C "${BUILDROOT}/BUILD" "${KMOD}-src"
rm -rf "${SRC}"
cp "/kernel-modules/${KMOD}/${KMOD}.spec" "${BUILDROOT}/SPECS/"

# ── Install signing keys ──────────────────────────────────────
info "Installing signing keys for Secure Boot..."
[[ -n "${FERRET_SB_KEY:-}" ]] || fail "FERRET_SB_KEY env var not set"
[[ -f /ferret-sb.der ]] || fail "/ferret-sb.der not found"
mkdir -p "${SIGNDIR}"
printf '%s\n' "${FERRET_SB_KEY}" > "${SIGNDIR}/private_key.priv"
chmod 600 "${SIGNDIR}/private_key.priv"
cp /ferret-sb.der "${SIGNDIR}/public_key.der"
ok "Signing keys installed"

# ── Build RPMs ────────────────────────────────────────────────
info "Building RPMs..."
rpmbuild -bb "${BUILDROOT}/SPECS/${KMOD}.spec" \
    --define "_topdir ${BUILDROOT}" \
    --define "kernel_version ${KERNEL_VERSION}" \
    --define "kmod_version ${VERSION}"
ok "RPMs built"

mapfile -t RPMS < <(find "${BUILDROOT}/RPMS" -name '*.rpm' | sort)
[[ ${#RPMS[@]} -gt 0 ]] || fail "No RPMs found after build"
ok "Built RPMs:"
for rpm in "${RPMS[@]}"; do say "  ${CYAN}◈${NC}  $(basename "$rpm")"; done

# ── Verify every expected module is in the RPM and signed ─────
info "Verifying module signatures..."
KMOD_RPM="$(printf '%s\n' "${RPMS[@]}" | grep "/kmod-${KMOD}-" | head -1)"
[[ -n "${KMOD_RPM}" ]] || fail "kmod RPM not found for verification"
VERIFY_DIR="$(mktemp -d)"
pushd "${VERIFY_DIR}" > /dev/null
rpm2cpio "${KMOD_RPM}" | cpio -idm --quiet
for name in "${MODULES[@]}"; do
    mod="$(find . -type f -name "${name}.ko" | head -1)"
    [[ -n "${mod}" ]] || fail "${name}.ko missing from $(basename "${KMOD_RPM}")"
    signer="$(modinfo -F signer "${mod}" 2>/dev/null || true)"
    [[ -n "${signer}" ]] || fail "Unsigned module: ${name}.ko"
    ok "Signed by '${signer}': ${name}.ko"
done
popd > /dev/null
rm -rf "${VERIFY_DIR}"
ok "All modules verified signed"

# ── Copy to output ────────────────────────────────────────────
cp "${RPMS[@]}" /output/
rm -rf "${BUILDROOT}" "${SIGNDIR}"
ok "${KMOD} kmod build complete"
