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
PACKAGES=(hid-tmff2 hid-tmff2-akmod-modules)  # made beside the kmod
EXTRA_BUILD_DEPS=()

source "${KMODS_LIB:?run it with .github/scripts/run-recipe.sh}"

say ""
say "${MAGENTA}${BOLD}  ◈  ${KMOD} kmod build${NC}"
say ""

# ── Paths ─────────────────────────────────────────────────────
BUILDROOT="/kernel-modules/rpmbuild"
SIGNDIR="/tmp/reynard-sign"
SRC="${BUILDROOT}/BUILD/${KMOD}-src"

# ── What it is built from ─────────────────────────────────────
# tag:      the highest version tag, e.g. v0.15.4 -> 0.15.4
# snapshot: the default branch's HEAD
if [[ "${SOURCE_MODE}" == "tag" ]]; then
    TAG="$(latest_version_tag "${UPSTREAM}.git")"
    [[ -n "$TAG" ]] || fail "Could not find a version tag of ${KMOD}"
    describe_tag "${UPSTREAM}.git" "${TAG}"
else
    describe_head "${UPSTREAM}.git"
fi
describe_rpms "kmod-${KMOD}-${KERNEL_VERSION}" "${PACKAGES[@]}"
build_deps \
    kernel-devel-matched-"${KERNEL_VERSION}" \
    gcc make rpm-build git cpio kmod systemd-rpm-macros \
    "${EXTRA_BUILD_DEPS[@]}"
describe_done

mkdir -p "${BUILDROOT}"/{BUILD,RPMS,SOURCES,SPECS,SRPMS}

# ── Fetch source and work out the version ─────────────────────
# A snapshot is versioned like Fedora's (and like Terra did):
# <last tag>^<commit date>git.<sha>
if [[ "${SOURCE_MODE}" == "tag" ]]; then
    info "Cloning ${KMOD} ${TAG}..."
    git clone --depth=1 --branch "${TAG}" "${UPSTREAM}.git" "${SRC}"
    VERSION="$(echo "${TAG#v}" | tr '-' '~')"
else
    info "Cloning ${KMOD} default branch..."
    git clone --depth=1 "${UPSTREAM}.git" "${SRC}"
    BASE="$(latest_version_tag "${UPSTREAM}.git")"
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
[[ -n "${REYNARD_SB_KEY:-}" ]] || fail "REYNARD_SB_KEY env var not set"
[[ -f /reynard-sb.der ]] || fail "/reynard-sb.der not found"
mkdir -p "${SIGNDIR}"
printf '%s\n' "${REYNARD_SB_KEY}" > "${SIGNDIR}/private_key.priv"
chmod 600 "${SIGNDIR}/private_key.priv"
cp /reynard-sb.der "${SIGNDIR}/public_key.der"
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
