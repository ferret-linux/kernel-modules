#!/usr/bin/env bash
# ================================================================
#  hid-fanatecff — kmod build script
#  Built from the latest upstream release of gotzl/hid-fanatecff.
#  (Terra's akmod was dropped: it shipped an akmod requiring a newer
#  hid-fanatecff-kmod-common than Terra published, breaking installs.)
# ================================================================

source "${KMODS_LIB:?run it with .github/scripts/run-recipe.sh}"

say ""
say "${MAGENTA}${BOLD}╔══════════════════════════════════════════╗${NC}"
say "${MAGENTA}${BOLD}║   ◈  hid-fanatecff kmod build           ║${NC}"
say "${MAGENTA}${BOLD}╚══════════════════════════════════════════╝${NC}"
say ""

# ── Paths ─────────────────────────────────────────────────────
BUILDROOT="/kernel-modules/rpmbuild"
SIGNDIR="/tmp/reynard-sign"

# ── Detect latest hid-fanatecff release ───────────────────────
info "Detecting latest hid-fanatecff release..."
FTEC_TAG="$(latest_release gotzl/hid-fanatecff)"

# RPM-legal version: drop a leading 'v', and '-' is illegal in Version
# ('~' is its rpm equivalent and sorts a prerelease before the final).
FTEC_VERSION="$(echo "${FTEC_TAG#v}" | tr '-' '~')"
ok "hid-fanatecff tag: ${FTEC_TAG} → RPM version: ${FTEC_VERSION}"

# ── What it is built from ─────────────────────────────────────
describe_tag "https://github.com/gotzl/hid-fanatecff.git" "${FTEC_TAG}"
describe_rpms "kmod-hid-fanatecff-${KERNEL_VERSION}" hid-fanatecff hid-fanatecff-akmod-modules
build_deps \
    kernel-devel-matched-"${KERNEL_VERSION}" \
    gcc \
    make \
    rpm-build \
    git \
    cpio \
    kmod \
    systemd-rpm-macros
describe_done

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
[[ -n "${REYNARD_SB_KEY:-}" ]] || fail "REYNARD_SB_KEY env var not set"
[[ -f /reynard-sb.der ]] || fail "/reynard-sb.der not found"
mkdir -p "${SIGNDIR}"
printf '%s\n' "${REYNARD_SB_KEY}" > "${SIGNDIR}/private_key.priv"
chmod 600 "${SIGNDIR}/private_key.priv"
cp /reynard-sb.der "${SIGNDIR}/public_key.der"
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
