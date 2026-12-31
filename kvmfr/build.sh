#!/usr/bin/env bash
# ================================================================
#  kvmfr — kmod + Looking Glass client build script
#  Ported from HikariKnight's kvmfr-kmod.spec (looking-glass-kvmfr-akmod)
#  Source: gnif/LookingGlass (upstream Looking Glass), latest release.
#  The client is built from the same tag as the module, because Looking
#  Glass requires the client and the host in the VM to be one version.
# ================================================================

source "${KMODS_LIB:?run it with .github/scripts/run-recipe.sh}"

say ""
say "${MAGENTA}${BOLD}╔══════════════════════════════════════════╗${NC}"
say "${MAGENTA}${BOLD}║   ◈  kvmfr kmod build                   ║${NC}"
say "${MAGENTA}${BOLD}╚══════════════════════════════════════════╝${NC}"
say ""

# ── Paths ─────────────────────────────────────────────────────
BUILDROOT="/kernel-modules/rpmbuild"
SIGNDIR="/tmp/reynard-sign"

# ── Detect latest LookingGlass release ────────────────────────
info "Detecting latest LookingGlass release..."
LG_TAG="$(latest_release gnif/LookingGlass)"

# Build an RPM-legal version from the tag:
#   strip leading non-numeric chars (B7 -> 7)
#   '-' is illegal in Version, and '~' is its rpm equivalent (8-rc1 -> 8~rc1),
#   which also sorts before the final 8 release, as a prerelease should.
LG_VERSION="$(echo "${LG_TAG}" | sed 's/^[A-Za-z]*//' | tr '-' '~')"
ok "LookingGlass tag: ${LG_TAG} -> RPM version: ${LG_VERSION}"

# ── What it is built from ─────────────────────────────────────
describe_tag "https://github.com/gnif/LookingGlass.git" "${LG_TAG}"
describe_rpms "kmod-kvmfr-${KERNEL_VERSION}" kvmfr-kmod-common looking-glass-client
build_deps \
    kernel-devel-matched-"${KERNEL_VERSION}" \
    gcc \
    gcc-c++ \
    make \
    cmake \
    pkgconf-pkg-config \
    binutils \
    gawk \
    rpm-build \
    git \
    cpio \
    kmod \
    systemd-rpm-macros \
    desktop-file-utils \
    fontconfig-devel \
    fuse3-devel \
    libglvnd-devel \
    gmp-devel \
    nettle-devel \
    spice-protocol \
    libxkbcommon-devel \
    elfutils-devel \
    libunwind-devel \
    libX11-devel \
    libXfixes-devel \
    libXi-devel \
    libXinerama-devel \
    libXScrnSaver-devel \
    libXcursor-devel \
    libXpresent-devel \
    libXrandr-devel \
    wayland-devel \
    wayland-protocols-devel \
    libdecor-devel \
    libsamplerate-devel \
    pipewire-devel \
    pulseaudio-libs-devel \
    usbredir-devel
describe_done

# ── Setup rpmbuild dirs ───────────────────────────────────────
info "Setting up rpmbuild directories..."
mkdir -p "${BUILDROOT}/BUILD" \
         "${BUILDROOT}/RPMS" \
         "${BUILDROOT}/SOURCES" \
         "${BUILDROOT}/SPECS" \
         "${BUILDROOT}/SRPMS"
ok "rpmbuild directories ready"

# ── Clone LookingGlass source at latest release tag ───────────
# The client needs the submodules (LGMP, PureSpice, cimgui, ...).
info "Cloning LookingGlass ${LG_TAG}..."
git clone --depth=1 --branch "${LG_TAG}" \
    --recurse-submodules --shallow-submodules \
    https://github.com/gnif/LookingGlass.git \
    "${BUILDROOT}/BUILD/looking-glass-${LG_VERSION}"
# Without .git in the tarball the client would report version UNKNOWN;
# version.cmake reads VERSION first, as in upstream release tarballs.
echo "${LG_TAG}" > "${BUILDROOT}/BUILD/looking-glass-${LG_VERSION}/VERSION"
ok "Source cloned"

# ── Create source tarball ─────────────────────────────────────
info "Creating source tarball..."
tar -czf "${BUILDROOT}/SOURCES/looking-glass-${LG_VERSION}.tar.gz" \
    --exclude=.git \
    -C "${BUILDROOT}/BUILD" "looking-glass-${LG_VERSION}"
rm -rf "${BUILDROOT}/BUILD/looking-glass-${LG_VERSION}"
ok "Source tarball created: looking-glass-${LG_VERSION}.tar.gz"

# ── Install signing keys ──────────────────────────────────────
info "Installing signing keys for Secure Boot..."
[[ -n "${REYNARD_SB_KEY:-}" ]] || fail "REYNARD_SB_KEY env var not set"
[[ -f /reynard-sb.der ]] || fail "/reynard-sb.der not found"
mkdir -p "${SIGNDIR}"
printf '%s\n' "${REYNARD_SB_KEY}" > "${SIGNDIR}/private_key.priv"
chmod 600 "${SIGNDIR}/private_key.priv"
cp /reynard-sb.der "${SIGNDIR}/public_key.der"
ok "Signing keys installed"

# ── Copy spec ─────────────────────────────────────────────────
info "Copying spec file..."
cp /kernel-modules/kvmfr/kvmfr.spec "${BUILDROOT}/SPECS/"
ok "Spec file copied"

# ── Build RPMs ────────────────────────────────────────────────
info "Building RPMs..."
rpmbuild -bb "${BUILDROOT}/SPECS/kvmfr.spec" \
    --define "_topdir ${BUILDROOT}" \
    --define "kernel_version ${KERNEL_VERSION}" \
    --define "kmod_version ${LG_VERSION}"
ok "RPMs built"

# ── Verify & list built RPMs ──────────────────────────────────
info "Verifying built RPMs..."
mapfile -t RPMS < <(find "${BUILDROOT}/RPMS" -name '*.rpm' | sort)
[[ ${#RPMS[@]} -gt 0 ]] || fail "No RPMs found after build"

ok "Built RPMs:"
for rpm in "${RPMS[@]}"; do
    say "  ${CYAN}◈${NC}  $(basename "$rpm")"
done

# ── Verify kmod is signed ─────────────────────────────────────
info "Verifying kvmfr kmod..."
KMOD_RPM="$(printf '%s\n' "${RPMS[@]}" | grep '/kmod-kvmfr-' | head -1)"
[[ -n "${KMOD_RPM}" ]] || fail "kmod RPM not found for verification"

VERIFY_DIR="$(mktemp -d)"
pushd "${VERIFY_DIR}" > /dev/null
rpm2cpio "${KMOD_RPM}" | cpio -idm --quiet

MOD_FILE="$(find . -type f -name 'kvmfr.ko' | head -1)"
[[ -n "${MOD_FILE}" ]] || fail "kvmfr.ko not found inside built RPM"
modinfo "${MOD_FILE}" > /dev/null || fail "modinfo failed on kvmfr.ko"
signer="$(modinfo -F signer "${MOD_FILE}" 2>/dev/null || true)"
[[ -n "${signer}" ]] || fail "kvmfr.ko is not signed"
ok "kvmfr.ko verified: version $(modinfo -F version "${MOD_FILE}" 2>/dev/null || echo unknown), signed by '${signer}'"

popd > /dev/null
rm -rf "${VERIFY_DIR}"

# ── Verify client reports the release version ─────────────────
info "Verifying looking-glass-client..."
CLIENT_RPM="$(printf '%s\n' "${RPMS[@]}" | grep '/looking-glass-client-' | head -1)"
[[ -n "${CLIENT_RPM}" ]] || fail "looking-glass-client RPM not found"
VERIFY_DIR="$(mktemp -d)"
pushd "${VERIFY_DIR}" > /dev/null
rpm2cpio "${CLIENT_RPM}" | cpio -idm --quiet
grep -qaF "${LG_TAG}" usr/bin/looking-glass-client \
    || fail "looking-glass-client does not embed version ${LG_TAG}"
ok "looking-glass-client embeds version ${LG_TAG}"
popd > /dev/null
rm -rf "${VERIFY_DIR}"

# ── Copy to output ────────────────────────────────────────────
info "Copying RPMs to /output/..."
cp "${RPMS[@]}" /output/
ok "RPMs copied to /output/"

# ── Cleanup ───────────────────────────────────────────────────
info "Cleaning up build directory..."
rm -rf "${BUILDROOT}" "${SIGNDIR}"
ok "Cleanup complete"

say ""
say "${MAGENTA}${BOLD}╔══════════════════════════════════════════════╗${NC}"
say "${MAGENTA}${BOLD}║   ◆  kvmfr build complete                   ║${NC}"
say "${MAGENTA}${BOLD}╚══════════════════════════════════════════════╝${NC}"
say ""
