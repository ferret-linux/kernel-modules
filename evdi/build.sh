#!/usr/bin/env bash
# ================================================================
#  evdi — kmod build script
# ================================================================

source "${KMODS_LIB:?run it with .github/scripts/run-recipe.sh}"

say ""
say "${MAGENTA}${BOLD}╔══════════════════════════════════════════╗${NC}"
say "${MAGENTA}${BOLD}║   ◈  evdi kmod build                    ║${NC}"
say "${MAGENTA}${BOLD}╚══════════════════════════════════════════╝${NC}"
say ""

mkdir -p /var/tmp
chmod 1777 /var/tmp

# ── Install dnf5 plugins ──────────────────────────────────────
info "Installing dnf5 plugins..."
dnf install -y --setopt=install_weak_deps=False dnf5-plugins
ok "dnf5 plugins installed"

# ── Add negativo17 multimedia repo ────────────────────────────
info "Adding negativo17 multimedia repo..."
dnf config-manager addrepo \
    --from-repofile=https://negativo17.org/repos/fedora-multimedia.repo
dnf config-manager setopt fedora-multimedia.enabled=1
dnf config-manager setopt fedora-multimedia.priority=90
dnf makecache
ok "negativo17 multimedia repo added"

# ── What it is built from ─────────────────────────────────────
describe_dnf akmod-evdi libevdi displaylink
describe_rpms "kmod-evdi-${KERNEL_VERSION}" libevdi displaylink
describe_done

# ── Install build deps ────────────────────────────────────────
info "Installing build dependencies for kernel: ${KERNEL_VERSION}..."
dnf install -y --setopt=install_weak_deps=False \
    kernel-devel-matched-"${KERNEL_VERSION}" \
    akmods
ok "Build dependencies installed"

# ── Install signing keys for akmods ──────────────────────────
info "Installing signing keys for Secure Boot..."
[[ -n "${REYNARD_SB_KEY:-}" ]] || fail "REYNARD_SB_KEY env var not set"
[[ -f /reynard-sb.der ]] || fail "/reynard-sb.der not found"

mkdir -p /etc/pki/akmods/private /etc/pki/akmods/certs
chown root:akmods /etc/pki/akmods/private /etc/pki/akmods/certs
chmod 750 /etc/pki/akmods/private
chmod 755 /etc/pki/akmods/certs

printf '%s\n' "${REYNARD_SB_KEY}" > /etc/pki/akmods/private/private_key.priv
chown root:akmods /etc/pki/akmods/private/private_key.priv
chmod 640 /etc/pki/akmods/private/private_key.priv

cp /reynard-sb.der /etc/pki/akmods/certs/public_key.der
chown root:akmods /etc/pki/akmods/certs/public_key.der
chmod 640 /etc/pki/akmods/certs/public_key.der

ok "Signing keys installed"

# ── Patch akmodsbuild for container compatibility ─────────────
warn "Applying akmodsbuild container workaround..."
cp /usr/sbin/akmodsbuild /usr/sbin/akmodsbuild.backup
sed -i '/if \[\[ -w \/var \]\] ; then/,/fi/d' /usr/sbin/akmodsbuild
ok "akmodsbuild patched"

# ── Install akmod source package ──────────────────────────────
info "Installing akmod-evdi..."
dnf install -y --setopt=install_weak_deps=False akmod-evdi
ok "akmod-evdi installed"

# ── Build kmod ────────────────────────────────────────────────
info "Building evdi kmod for ${KERNEL_VERSION}..."
export CFLAGS="-fno-pie -no-pie"
akmods --force --kernels "${KERNEL_VERSION}" --kmod evdi
unset CFLAGS
ok "evdi kmod built"

# ── Restore akmodsbuild ───────────────────────────────────────
mv /usr/sbin/akmodsbuild.backup /usr/sbin/akmodsbuild
ok "akmodsbuild restored"

# ── Verify kmod ───────────────────────────────────────────────
info "Verifying evdi kmod..."
MODULE_PATH="$(find "/usr/lib/modules/${KERNEL_VERSION}" -type f \
    \( -name 'evdi.ko' -o -name 'evdi.ko.xz' -o -name 'evdi.ko.zst' \) \
    | head -n1)"

[[ -n "$MODULE_PATH" ]] || \
    (find /var/cache/akmods/evdi/ -name '*.log' -print -exec cat {} \; \
     && fail "evdi module not found under /usr/lib/modules/${KERNEL_VERSION}")

modinfo "$MODULE_PATH" > /dev/null || \
    (find /var/cache/akmods/evdi/ -name '*.log' -print -exec cat {} \; \
     && fail "evdi kmod verification failed")
ok "evdi kmod verified: $(basename "$MODULE_PATH")"

# ── Locate built RPM ──────────────────────────────────────────
info "Locating built evdi kmod RPM..."
shopt -s nullglob
RPMS=(/var/cache/akmods/evdi/kmod-evdi-*.rpm)
shopt -u nullglob

[[ ${#RPMS[@]} -gt 0 ]] || \
    (cat /var/cache/akmods/evdi/*.failed.log 2>/dev/null; \
     fail "No evdi kmod RPM found in /var/cache/akmods/evdi/")

ok "Built RPMs:"
for rpm in "${RPMS[@]}"; do
    say "  ${CYAN}◈${NC}  $(basename "$rpm")"
done

# ── Verify module signatures ──────────────────────────────────
info "Verifying module signatures..."
for rpm in "${RPMS[@]}"; do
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

# ── Download companion packages ───────────────────────────────
info "Downloading evdi companion packages..."
dnf download -y --destdir /output/ \
    --arch x86_64 --arch noarch    \
    libevdi \
    displaylink
ok "Companion packages downloaded"

# ── Copy to output ────────────────────────────────────────────
info "Copying RPMs to /output/..."
cp "${RPMS[@]}" /output/
ok "RPMs copied to /output/"

say ""
say "${MAGENTA}${BOLD}╔══════════════════════════════════════════════════╗${NC}"
say "${MAGENTA}${BOLD}║   ◆  evdi kmod build complete                   ║${NC}"
say "${MAGENTA}${BOLD}╚══════════════════════════════════════════════════╝${NC}"
say ""