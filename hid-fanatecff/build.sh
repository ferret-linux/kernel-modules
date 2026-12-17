#!/usr/bin/env bash
# ================================================================
#  hid-fanatecff — kmod build script
#  Built from the latest upstream release of gotzl/hid-fanatecff.
#  (Terra's akmod was dropped: it shipped an akmod requiring a newer
#  hid-fanatecff-kmod-common than Terra published, breaking installs.)
# ================================================================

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
say "${MAGENTA}${BOLD}╔══════════════════════════════════════════╗${NC}"
say "${MAGENTA}${BOLD}║   ◈  hid-fanatecff kmod build           ║${NC}"
say "${MAGENTA}${BOLD}╚══════════════════════════════════════════╝${NC}"
say ""

# ── Paths ─────────────────────────────────────────────────────
BUILDROOT="/kernel-modules/rpmbuild"
SIGNDIR="/tmp/ferret-sign"

# No package upgrades in this buildroot: the module must be built for
# the kernel in the base image, which is the kernel the images ship.

# ── Detect kernel version ─────────────────────────────────────
info "Detecting latest kernel version..."
KERNEL_VERSION="$(rpm -q kernel \
    --queryformat '%{VERSION}-%{RELEASE}.%{ARCH}\n' \
    | sort -V | tail -1)"
[[ -n "$KERNEL_VERSION" ]] || fail "Could not detect kernel version"
ok "Kernel version: ${KERNEL_VERSION}"

# ── Detect latest hid-fanatecff release ───────────────────────
# Resolved via the /releases/latest redirect rather than the REST API:
# unauthenticated API calls from shared CI runners are rate limited (403),
# and this needs no token.
info "Detecting latest hid-fanatecff release..."
FTEC_TAG="$(curl -fsSI -o /dev/null -w '%{redirect_url}' \
    https://github.com/gotzl/hid-fanatecff/releases/latest \
    | sed 's#.*/tag/##')"
[[ -n "$FTEC_TAG" ]] || fail "Could not detect latest hid-fanatecff release"

# RPM-legal version: drop a leading 'v', and '-' is illegal in Version
# ('~' is its rpm equivalent and sorts a prerelease before the final).
FTEC_VERSION="$(echo "${FTEC_TAG#v}" | tr '-' '~')"
ok "hid-fanatecff tag: ${FTEC_TAG} → RPM version: ${FTEC_VERSION}"

# ── Install build dependencies ────────────────────────────────
info "Installing build dependencies..."
dnf install -y --setopt=install_weak_deps=False \
    kernel-devel-matched-"${KERNEL_VERSION}" \
    gcc \
    make \
    rpm-build \
    git \
    cpio \
    kmod \
    systemd-rpm-macros
ok "Build dependencies installed"

# ── Setup rpmbuild dirs ───────────────────────────────────────
info "Setting up rpmbuild directories..."
mkdir -p "${BUILDROOT}/BUILD" \
         "${BUILDROOT}/RPMS" \
         "${BUILDROOT}/SOURCES" \
         "${BUILDROOT}/SPECS" \
         "${BUILDROOT}/SRPMS"
ok "rpmbuild directories ready"

# ── Clone source at latest release tag ────────────────────────
info "Cloning hid-fanatecff ${FTEC_TAG}..."
git clone --depth=1 --branch "${FTEC_TAG}" \
    https://github.com/gotzl/hid-fanatecff.git \
    "${BUILDROOT}/BUILD/hid-fanatecff-${FTEC_VERSION}"
ok "Source cloned"

# ── Create source tarball ─────────────────────────────────────
info "Creating source tarball..."
tar -czf "${BUILDROOT}/SOURCES/hid-fanatecff-${FTEC_VERSION}.tar.gz" \
    --exclude=.git \
    -C "${BUILDROOT}/BUILD" "hid-fanatecff-${FTEC_VERSION}"
ok "Source tarball created: hid-fanatecff-${FTEC_VERSION}.tar.gz"

# ── Copy spec ─────────────────────────────────────────────────
info "Copying spec file..."
cp /kernel-modules/hid-fanatecff/hid-fanatecff.spec "${BUILDROOT}/SPECS/"
ok "Spec file copied"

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
rpmbuild -bb "${BUILDROOT}/SPECS/hid-fanatecff.spec" \
    --define "_topdir ${BUILDROOT}" \
    --define "kernel_version ${KERNEL_VERSION}" \
    --define "kmod_version ${FTEC_VERSION}"
ok "RPMs built"

# ── Verify & list built RPMs ──────────────────────────────────
info "Verifying built RPMs..."
mapfile -t RPMS < <(find "${BUILDROOT}/RPMS" -name '*.rpm' | sort)
[[ ${#RPMS[@]} -gt 0 ]] || fail "No RPMs found after build"

ok "Built RPMs:"
for rpm in "${RPMS[@]}"; do
    say "  ${CYAN}◈${NC}  $(basename "$rpm")"
done

# ── Verify module signature ───────────────────────────────────
info "Verifying module signatures..."
KMOD_RPM="$(printf '%s\n' "${RPMS[@]}" | grep '/kmod-hid-fanatecff-' | head -1)"
[[ -n "${KMOD_RPM}" ]] || fail "kmod RPM not found for verification"

VERIFY_DIR="$(mktemp -d)"
pushd "${VERIFY_DIR}" > /dev/null
rpm2cpio "${KMOD_RPM}" | cpio -idm --quiet

found=0
while IFS= read -r -d '' mod; do
    found=1
    signer="$(modinfo -F signer "${mod}" 2>/dev/null || true)"
    [[ -n "${signer}" ]] \
        || fail "Unsigned module found in $(basename "${KMOD_RPM}"): $(basename "${mod}")"
    ok "Signed by '${signer}': $(basename "${mod}")"
done < <(find . -type f -name '*.ko' -print0)
[[ ${found} -eq 1 ]] || fail "No kernel module found inside $(basename "${KMOD_RPM}")"

popd > /dev/null
rm -rf "${VERIFY_DIR}"
ok "All modules verified signed"

# ── Copy to output ────────────────────────────────────────────
info "Copying RPMs to /output/..."
cp "${RPMS[@]}" /output/
ok "RPMs copied to /output/"

# ── Cleanup ───────────────────────────────────────────────────
info "Cleaning up build directory..."
rm -rf "${BUILDROOT}" "${SIGNDIR}"
ok "Cleanup complete"

say ""
say "${MAGENTA}${BOLD}╔══════════════════════════════════════════════════╗${NC}"
say "${MAGENTA}${BOLD}║   ◆  hid-fanatecff kmod build complete          ║${NC}"
say "${MAGENTA}${BOLD}╚══════════════════════════════════════════════════╝${NC}"
say ""
