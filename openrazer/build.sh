#!/usr/bin/env bash
# ================================================================
#  openrazer — kmod build script
# ================================================================

source "${KMODS_LIB:?run it with .github/scripts/run-recipe.sh}"

say ""
say "${MAGENTA}${BOLD}╔══════════════════════════════════════════╗${NC}"
say "${MAGENTA}${BOLD}║   ◈  openrazer kmod build               ║${NC}"
say "${MAGENTA}${BOLD}╚══════════════════════════════════════════╝${NC}"
say ""

# ── Paths ─────────────────────────────────────────────────────
BUILDROOT="/kernel-modules/rpmbuild"

# ── Detect openrazer version ──────────────────────────────────
info "Detecting latest openrazer release..."
OPENRAZER_TAG="$(latest_release openrazer/openrazer)"

# strip leading v for RPM version field
OPENRAZER_VERSION="${OPENRAZER_TAG#v}"
ok "openrazer tag: ${OPENRAZER_TAG} → RPM version: ${OPENRAZER_VERSION}"

# ── What it is built from ─────────────────────────────────────
describe_tag "https://github.com/openrazer/openrazer.git" "${OPENRAZER_TAG}"
describe_rpms "kmod-openrazer-${KERNEL_VERSION}" openrazer-kmod-common
build_deps \
    kernel-devel-matched-"${KERNEL_VERSION}" \
    gcc \
    make \
    rpm-build \
    git \
    python3 \
    python3-setuptools \
    python3-dbus \
    python3-gobject \
    python3-pyudev \
    python3-daemonize \
    python3-setproctitle \
    python3-devel \
    python3-rpm-macros \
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

# ── Clone openrazer source at latest release tag ──────────────
info "Cloning openrazer ${OPENRAZER_TAG}..."
git clone --depth=1 --branch "${OPENRAZER_TAG}" \
    https://github.com/openrazer/openrazer.git \
    "${BUILDROOT}/BUILD/openrazer-${OPENRAZER_VERSION}"
ok "Source cloned"

# ── Create source tarball ─────────────────────────────────────
info "Creating source tarball..."
tar -czf "${BUILDROOT}/SOURCES/openrazer-${OPENRAZER_VERSION}.tar.gz" \
    -C "${BUILDROOT}/BUILD" openrazer-${OPENRAZER_VERSION}
ok "Source tarball created: openrazer-${OPENRAZER_VERSION}.tar.gz"

# ── Copy spec ─────────────────────────────────────────────────
info "Copying spec file..."
cp /kernel-modules/openrazer/openrazer.spec "${BUILDROOT}/SPECS/"
ok "Spec file copied"

# ── Install signing keys ──────────────────────────────────────
info "Installing signing keys for Secure Boot..."
[[ -n "${REYNARD_SB_KEY:-}" ]] || fail "REYNARD_SB_KEY env var not set"
[[ -f /reynard-sb.der ]] || fail "/reynard-sb.der not found"
mkdir -p /tmp/zodium-sign
printf '%s\n' "${REYNARD_SB_KEY}" > /tmp/zodium-sign/private_key.priv
chmod 600 /tmp/zodium-sign/private_key.priv
cp /reynard-sb.der /tmp/zodium-sign/public_key.der
ok "Signing keys installed"

# ── Build RPMs ────────────────────────────────────────────────
info "Building RPMs..."
rpmbuild -bb "${BUILDROOT}/SPECS/openrazer.spec" \
    --define "_topdir ${BUILDROOT}" \
    --define "kernel_version ${KERNEL_VERSION}" \
    --define "kmod_version ${OPENRAZER_VERSION}"
ok "RPMs built"

# ── Verify & list built RPMs ──────────────────────────────────
info "Verifying built RPMs..."
mapfile -t RPMS < <(find "${BUILDROOT}/RPMS" -name '*.rpm' | sort)
[[ ${#RPMS[@]} -gt 0 ]] || fail "No RPMs found after build"

ok "Built RPMs:"
for rpm in "${RPMS[@]}"; do
    say "  ${CYAN}◈${NC}  $(basename "$rpm")"
done

# ── Verify module signatures ──────────────────────────────────
info "Verifying module signatures..."
KMOD_RPM="$(printf '%s\n' "${RPMS[@]}" | grep 'kmod-openrazer-' | head -1)"
[[ -n "${KMOD_RPM}" ]] || fail "kmod RPM not found for verification"
for rpm in "${KMOD_RPM}"; do
    VERIFY_DIR="$(mktemp -d)"
    pushd "${VERIFY_DIR}" > /dev/null
    rpm2cpio "${rpm}" | cpio -idm --quiet

    while IFS= read -r -d '' mod; do
        if [[ "${mod}" == *.xz ]]; then
            xz -dc "${mod}" > "${mod%.xz}"
            mod="${mod%.xz}"
        elif [[ "${mod}" == *.zst ]]; then
            zstd -dc "${mod}" > "${mod%.zst}"
            mod="${mod%.zst}"
        fi
        signer="$(modinfo -F signer "${mod}" 2>/dev/null || true)"
        [[ -n "${signer}" ]] \
            || fail "Unsigned module found in $(basename "${rpm}"): $(basename "${mod}")"
        ok "Signed by '${signer}': $(basename "${mod}")"
    done < <(find . -type f \( -name '*.ko' -o -name '*.ko.xz' -o -name '*.ko.zst' \) -print0)

    popd > /dev/null
    rm -rf "${VERIFY_DIR}"
done
ok "All modules verified signed"

# ── Copy to output ────────────────────────────────────────────
info "Copying RPMs to /output/..."
cp "${RPMS[@]}" /output/
ok "RPMs copied to /output/"

# ── Cleanup ───────────────────────────────────────────────────
info "Cleaning up build directory..."
rm -rf "${BUILDROOT}" /tmp/zodium-sign
ok "Cleanup complete"

say ""
say "${MAGENTA}${BOLD}╔══════════════════════════════════════════════════╗${NC}"
say "${MAGENTA}${BOLD}║   ◆  openrazer build complete                   ║${NC}"
say "${MAGENTA}${BOLD}╚══════════════════════════════════════════════════╝${NC}"
say ""