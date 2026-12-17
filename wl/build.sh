#!/usr/bin/env bash
# ================================================================
#  wl — kmod build script
#  Broadcom STA (wl) Wi-Fi driver for BCM4311/4312/4313/4321/4322/
#  43142/43224/43225/43227/43228/4331/4360/4352 chips.
#
#  Broadcom's last release (6.30.223.271, 2015) is a binary blob plus
#  shim source that no longer builds on current kernels by itself. RPM
#  Fusion keeps it building with a series of patches. This script takes
#  them from RPM Fusion's package repos (latest commit, logged), applies
#  them in RPM Fusion's order through wl/wl.spec, and checks the blob
#  against both RPM Fusion's md5 and the sha256 pinned below.
#  (This replaced Terra's akmod, keeping its package names.)
# ================================================================

set -Eeuo pipefail

# ── Settings ──────────────────────────────────────────────────
KMOD="wl"
WL_VERSION="6.30.223.271"
BLOB="hybrid-v35_64-nodebug-pcoem-6_30_223_271.tar.gz"
BLOB_URL="https://docs.broadcom.com/docs-and-downloads/docs/linux_sta/${BLOB}"
BLOB_SHA256="5f79774d5beec8f7636b59c0fb07a03108eef1e3fd3245638b20858c714144be"
RF_KMOD_GIT="https://github.com/rpmfusion/wl-kmod.git"
RF_COMMON_GIT="https://github.com/rpmfusion/broadcom-wl.git"
MODULES=(wl)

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
RF="$(mktemp -d)"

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
    gcc make rpm-build git cpio kmod patch elfutils-libelf-devel \
    systemd-rpm-macros
ok "Build dependencies installed"

mkdir -p "${BUILDROOT}"/{BUILD,RPMS,SOURCES,SPECS,SRPMS} "${SRC}/patches" "${SRC}/common"

# ── RPM Fusion's patches and settings files ───────────────────
info "Fetching RPM Fusion's wl-kmod and broadcom-wl..."
git clone -q --depth=1 "${RF_KMOD_GIT}" "${RF}/wl-kmod"
git clone -q --depth=1 "${RF_COMMON_GIT}" "${RF}/broadcom-wl"
for repo in wl-kmod broadcom-wl; do
    ok "rpmfusion/${repo} at $(git -C "${RF}/${repo}" log -1 --format='%h (%cs) %s')"
done

RF_VERSION="$(sed -n 's/^Version:[[:space:]]*//p' "${RF}/wl-kmod/wl-kmod.spec" | head -1)"
[[ "${RF_VERSION}" == "${WL_VERSION}" ]] \
    || fail "RPM Fusion's wl-kmod is now ${RF_VERSION}, not ${WL_VERSION}: review it, then update the settings"

# The series is every PatchN: line of RPM Fusion's spec, in N order,
# which is the order its %prep applies them in.
sed -nE 's/^Patch([0-9]+):[[:space:]]*([^[:space:]]+).*/\1 \2/p' "${RF}/wl-kmod/wl-kmod.spec" \
    | sort -n | awk '{print $2}' > "${SRC}/patches/series"
[[ -s "${SRC}/patches/series" ]] || fail "No patches found in RPM Fusion's spec"
while read -r p; do
    cp "${RF}/wl-kmod/${p}" "${SRC}/patches/" || fail "RPM Fusion's spec names ${p}, which is missing"
done < "${SRC}/patches/series"
ok "$(wc -l < "${SRC}/patches/series") patches, last: $(tail -1 "${SRC}/patches/series")"

for f in broadcom-wl-blacklist.conf 20-wl.conf 90-broadcom-wl.conf \
         fedora.readme com.broadcom.wireless.hybrid.driver.metainfo.xml; do
    cp "${RF}/broadcom-wl/${f}" "${SRC}/common/" || fail "broadcom-wl has no ${f}"
done

# ── Broadcom's blob ───────────────────────────────────────────
info "Downloading ${BLOB}..."
curl -fsSL --retry 3 -o "${SRC}/${BLOB}" "${BLOB_URL}"
RF_MD5="$(awk -v f="${BLOB}" '$2 == f {print $1}' "${RF}/wl-kmod/sources")"
[[ "$(md5sum < "${SRC}/${BLOB}" | cut -d' ' -f1)" == "${RF_MD5}" ]] \
    || fail "${BLOB} does not match RPM Fusion's md5"
echo "${BLOB_SHA256}  ${SRC}/${BLOB}" | sha256sum -c --quiet \
    || fail "${BLOB} does not match the pinned sha256"
ok "Blob verified (RPM Fusion md5 and pinned sha256)"

tar -czf "${BUILDROOT}/SOURCES/${KMOD}-src.tar.gz" -C "${BUILDROOT}/BUILD" "${KMOD}-src"
rm -rf "${SRC}" "${RF}"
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
    --define "kmod_version ${WL_VERSION}" \
    --define "blob ${BLOB}"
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
