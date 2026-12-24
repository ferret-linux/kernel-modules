#!/usr/bin/env bash
# ================================================================
#  openzfs — kmod + utils build script
# ================================================================

set -Eeuo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; MAGENTA='\033[0;35m'; BOLD='\033[1m'; NC='\033[0m'

say()  { printf "$@"; printf '\n'; }
info() { say "${CYAN}◈${NC}  $*"; }
ok()   { say "${GREEN}◆${NC}  $*"; }
warn() { say "${YELLOW}◇${NC}  $*"; }
fail() { say "${RED}⦻${NC}  $*" >&2; exit 1; }

cleanup() {
    [[ -n "${WORK_DIR:-}" && -d "${WORK_DIR:-}" ]] && rm -rf "${WORK_DIR}"
    rm -rf /tmp/zodium-sign
}
trap cleanup EXIT

say ""
say "${MAGENTA}${BOLD}╔══════════════════════════════════════════╗${NC}"
say "${MAGENTA}${BOLD}║   ◈  openzfs kmod + utils build         ║${NC}"
say "${MAGENTA}${BOLD}╚══════════════════════════════════════════╝${NC}"
say ""

mkdir -p /var/tmp
chmod 1777 /var/tmp

# Packages are never upgraded in this buildroot: the kernel module must be
# built for the kernel the images ship, which is the kernel in the base
# image — not whatever Fedora published after it.

# ── Detect kernel version ─────────────────────────────────────
info "Detecting latest kernel version..."
KERNEL_VERSION="$(rpm -q kernel \
    --queryformat '%{VERSION}-%{RELEASE}.%{ARCH}\n' \
    | sort -V | tail -1)"
[[ -n "$KERNEL_VERSION" ]] || fail "Could not detect kernel version"
ok "Kernel: ${KERNEL_VERSION}"
KERNEL_SRC="/usr/src/kernels/${KERNEL_VERSION}"

# The module is built for the base image's kernel. If Fedora has already
# pruned that exact kernel's headers, wait for the next fedora-bootc:latest
# refresh instead of silently building for a kernel no image will run.
dnf -q --refresh repoquery --available \
    kernel-devel-matched-"${KERNEL_VERSION}" | grep -q . \
    || fail "kernel-devel-matched ${KERNEL_VERSION} is not in the repos — fedora-bootc:latest is behind a Fedora kernel bump; the next run will catch up"
ok "Kernel headers available for ${KERNEL_VERSION}"

# ── Install build dependencies ────────────────────────────────
info "Installing build dependencies..."
dnf install -y --setopt=install_weak_deps=False \
    kernel-devel-matched-"${KERNEL_VERSION}" \
    gcc \
    make \
    autoconf \
    automake \
    libtool \
    patch \
    rpm-build \
    curl \
    jq \
    gnupg2 \
    libtirpc-devel \
    libblkid-devel \
    libuuid-devel \
    libudev-devel \
    openssl-devel \
    zlib-ng-compat-devel \
    libaio-devel \
    libattr-devel \
    libffi-devel \
    libunwind-devel \
    libcurl-devel \
    elfutils-libelf-devel \
    python3-devel \
    python3-setuptools \
    python3-cffi \
    ncompress
ok "Build dependencies installed"

# ── Verify kernel headers ─────────────────────────────────────
info "Verifying kernel headers..."
[[ -d "$KERNEL_SRC" ]] || fail "Kernel headers missing at ${KERNEL_SRC}"
ok "Kernel headers: OK"

# ── Resolve ZFS version ───────────────────────────────────────
ZFS_MINOR_VERSION="${ZFS_MINOR_VERSION:-}"

# isolated workdir — avoids /tmp collisions on repeated runs
WORK_DIR="$(mktemp -d)"
cd "$WORK_DIR"

if [[ -n "${ZFS_MINOR_VERSION}" ]]; then
    # Pinned branch (e.g. ZFS_MINOR_VERSION=2.4): take the highest stable
    # release in it. Ordered by version, never by list position — the
    # releases list is newest-created first, and OpenZFS ships maintenance
    # releases for older branches (2.3.10 after 2.4.5) that must not win.
    info "Fetching ZFS release list for branch ${ZFS_MINOR_VERSION}..."
    # Authenticate when a token is provided: shared CI runner IPs are
    # otherwise rate limited by the REST API (403). Without a token this
    # still works for local runs, just with the lower anonymous quota.
    GITHUB_API_AUTH=()
    [[ -n "${GITHUB_TOKEN:-}" ]] \
        && GITHUB_API_AUTH=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
    curl -fLsS \
        -H "User-Agent: kernel-modules" \
        -H "Accept: application/vnd.github+json" \
        "${GITHUB_API_AUTH[@]}" \
        "https://api.github.com/repos/openzfs/zfs/releases?per_page=100" \
        -o zfs-releases.json

    ZFS_TAG="$(jq -r \
        --arg ZMB "zfs-${ZFS_MINOR_VERSION}." \
        '[ .[] | select(.prerelease==false and .draft==false)
               | .tag_name | select(startswith($ZMB))
        ] | .[]' \
        zfs-releases.json \
        | grep -E '^zfs-[0-9]+\.[0-9]+\.[0-9]+$' \
        | sort -V | tail -1)"
    ZFS_VERSION="${ZFS_TAG#zfs-}"
else
    # Default: GitHub's latest-flagged release, resolved via redirect like
    # the other source-built kmods. This needs no token and follows the
    # branch upstream designates latest, not whichever branch published
    # a maintenance release most recently.
    info "Detecting latest ZFS release..."
    ZFS_TAG="$(curl -fsSI -o /dev/null -w '%{redirect_url}' \
        https://github.com/openzfs/zfs/releases/latest \
        | sed 's#.*/tag/##')"
    [[ -n "${ZFS_TAG}" ]] || fail "Could not detect latest ZFS release"
    [[ "${ZFS_TAG}" =~ ^zfs-[0-9]+\.[0-9]+\.[0-9]+$ ]] \
        || fail "Latest ZFS release is not a plain stable tag: ${ZFS_TAG}"
    ZFS_VERSION="${ZFS_TAG#zfs-}"
fi

[[ -n "$ZFS_VERSION" && "$ZFS_VERSION" != "null" ]] \
    || fail "Could not resolve ZFS version"
ok "ZFS version: ${ZFS_VERSION}"

# ── Download tarball + signatures ─────────────────────────────
BASE_URL="https://github.com/openzfs/zfs/releases/download/zfs-${ZFS_VERSION}"

info "Downloading zfs-${ZFS_VERSION}.tar.gz..."
curl -fLsS -O "${BASE_URL}/zfs-${ZFS_VERSION}.tar.gz"
curl -fLsS -O "${BASE_URL}/zfs-${ZFS_VERSION}.tar.gz.asc"
curl -fLsS -O "${BASE_URL}/zfs-${ZFS_VERSION}.sha256.asc"
ok "Tarball and signatures downloaded"

# ── GPG verification ──────────────────────────────────────────
info "Setting up GPG keyring..."
export GNUPGHOME="${WORK_DIR}/.gnupg"
mkdir -p "${GNUPGHOME}"
chmod 700 "${GNUPGHOME}"
ok "GPG keyring ready: ${GNUPGHOME}"

info "Importing OpenZFS signing keys..."
gpg --yes --keyserver keyserver.ubuntu.com --recv D4598027
gpg --yes --keyserver keyserver.ubuntu.com --recv C77B9667
gpg --yes --keyserver keyserver.ubuntu.com --recv C6AF658B
ok "Signing keys imported"

info "Verifying tarball signature..."
gpg --verify "zfs-${ZFS_VERSION}.tar.gz.asc" "zfs-${ZFS_VERSION}.tar.gz" \
    || fail "Tarball signature verification FAILED"
ok "Tarball signature: OK"

info "Verifying checksum signature..."
gpg --verify "zfs-${ZFS_VERSION}.sha256.asc" \
    || fail "Checksum signature verification FAILED"
ok "Checksum signature: OK"

info "Verifying checksum..."
gpg --decrypt "zfs-${ZFS_VERSION}.sha256.asc" | sha256sum -c \
    || fail "Checksum verification FAILED"
ok "Checksum: OK"

# ── Extract source ────────────────────────────────────────────
info "Extracting zfs-${ZFS_VERSION}.tar.gz..."
tar -z -x --no-same-owner --no-same-permissions \
    -f "zfs-${ZFS_VERSION}.tar.gz"

ZFS_SRC="${WORK_DIR}/zfs-${ZFS_VERSION}"
[[ -d "$ZFS_SRC" ]] || fail "Source directory not found after extraction"
ok "Source extracted: ${ZFS_SRC}"

# ── ZFS ↔ kernel compatibility patch ──────────────────────────
# Patches ZFS (META + kernel API shims) ONLY when BOTH are true:
#   1. Upstream ZFS's own META does NOT yet support our kernel
#   2. Our kernel is still within the ceiling WE'VE approved
# Any other case (upstream already supports it, or older kernel)
# auto-skips with no changes. Kernel > our ceiling = hard fail,
# never silently patched. Once ZFS ships 7.3 support, this whole
# block — patch included — becomes a no-op on its own.
info "Checking ZFS kernel compatibility (META Linux-Maximum)..."
cd "$ZFS_SRC"

COMPAT_PATCH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/patches/linux-7.3.patch"

# ▼▼▼ YOU control this — highest kernel you've validated/approve for patching ▼▼▼
ZFS_MAX_ALLOWED_KVER="${ZFS_MAX_ALLOWED_KVER:-7.3}"
# ▲▲▲ bump this yourself once you've verified a newer kernel actually builds fine ▲▲▲

KERNEL_MAJMIN="$(printf '%s' "$KERNEL_VERSION" | grep -oP '^[0-9]+\.[0-9]+')"
[[ -n "$KERNEL_MAJMIN" ]] || fail "Could not parse kernel major.minor from ${KERNEL_VERSION}"

ZFS_META_MAX="$(awk -F': *' '/^Linux-Maximum:/{print $2}' META)"
[[ -n "$ZFS_META_MAX" ]] || fail "Could not read Linux-Maximum from META"

info "Kernel: ${KERNEL_MAJMIN}  |  ZFS declared max: ${ZFS_META_MAX}  |  Your approved ceiling: ${ZFS_MAX_ALLOWED_KVER}"

version_gt() {
    [[ "$1" == "$2" ]] && return 1
    [[ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" == "$1" ]]
}

if ! version_gt "$KERNEL_MAJMIN" "$ZFS_META_MAX"; then
    ok "ZFS already supports kernel ${KERNEL_MAJMIN} (max: ${ZFS_META_MAX}) — no patch needed"

elif version_gt "$KERNEL_MAJMIN" "$ZFS_MAX_ALLOWED_KVER"; then
    fail "Kernel ${KERNEL_MAJMIN} exceeds your approved ceiling (ZFS_MAX_ALLOWED_KVER=${ZFS_MAX_ALLOWED_KVER}). Refusing to auto-patch — bump ZFS_MAX_ALLOWED_KVER yourself once you've verified this kernel builds fine."

else
    warn "Kernel ${KERNEL_MAJMIN} exceeds ZFS's declared max (${ZFS_META_MAX}) but is within your approved ceiling (${ZFS_MAX_ALLOWED_KVER}) — applying compat patch"

    [[ -f "${COMPAT_PATCH}" ]] || fail "Compat patch not found: ${COMPAT_PATCH}"
    patch -p1 --dry-run -f < "${COMPAT_PATCH}" >/dev/null 2>&1 \
        || fail "Linux ${KERNEL_MAJMIN} compat patch does not apply cleanly to ZFS ${ZFS_VERSION}"
    patch -p1 -f < "${COMPAT_PATCH}" >/dev/null \
        || fail "Failed to apply Linux ${KERNEL_MAJMIN} compat patch"
    ok "Compat patch applied"

    sed -i "s/^Linux-Maximum:.*/Linux-Maximum:\t${KERNEL_MAJMIN}/" META
    ok "META patched: Linux-Maximum ${ZFS_META_MAX} -> ${KERNEL_MAJMIN}"

    info "Regenerating configure from patched META..."
    ./autogen.sh > /tmp/autogen.log 2>&1 \
        || { cat /tmp/autogen.log; fail "autogen.sh failed while regenerating configure"; }
    ok "configure regenerated"
fi

# ── Configure ─────────────────────────────────────────────────
info "Configuring for kernel ${KERNEL_VERSION}..."
cd "$ZFS_SRC"
if ! ./configure \
        --with-linux="${KERNEL_SRC}" \
        --with-linux-obj="${KERNEL_SRC}" \
        --enable-systemd; then
    [[ -f config.log ]] && cat config.log
    fail "configure failed"
fi
ok "Configure complete"

# ── Build RPMs ────────────────────────────────────────────────
info "Building RPMs..."
if ! make -j"$(nproc)" rpm-utils rpm-kmod; then
    [[ -f config.log ]] && cat config.log
    fail "Build failed"
fi
ok "RPMs built"

# ── Collect RPMs ──────────────────────────────────────────────
info "Collecting built RPMs..."

ALL_RPMS=()
while IFS= read -r -d '' rpm; do
    base="$(basename "$rpm")"
    [[ "$base" == *debuginfo* ]]  && continue
    [[ "$base" == *debugsource* ]] && continue
    [[ "$base" == *-devel-* ]]    && continue
    [[ "$base" == *dkms* ]]       && continue
    [[ "$base" == *test* ]]       && continue
    [[ "$base" == *.src.rpm ]]    && continue
    ALL_RPMS+=("$rpm")
done < <(find "${ZFS_SRC}" /root/rpmbuild/RPMS \
    -name "*.rpm" -print0 2>/dev/null)

[[ ${#ALL_RPMS[@]} -gt 0 ]] || fail "No RPMs collected"

ok "Collected ${#ALL_RPMS[@]} RPMs:"
for rpm in "${ALL_RPMS[@]}"; do
    say "  ${CYAN}◈${NC}  $(basename "$rpm")"
done

# ── Verify runtime package set ────────────────────────────────
info "Verifying runtime package set..."

check_pkg() {
    local pattern="$1" label="$2"
    for rpm in "${ALL_RPMS[@]}"; do
        [[ "$(basename "$rpm")" == ${pattern} ]] && return 0
    done
    fail "${label} not found in collected RPMs"
}

check_pkg "kmod-zfs-*"      "kmod-zfs (kernel module)"
check_pkg "zfs-[0-9]*"      "zfs (CLI tools)"
check_pkg "zfs-dracut-*"    "zfs-dracut (initrd hook)"
check_pkg "libnvpair[0-9]*" "libnvpair (runtime lib)"
check_pkg "libuutil[0-9]*"  "libuutil (runtime lib)"
check_pkg "libzfs[0-9]*"    "libzfs (runtime lib)"
check_pkg "libzpool[0-9]*"  "libzpool (runtime lib)"

ok "All runtime packages verified"

# ── Install signing keys ──────────────────────────────────────
info "Installing signing keys for Secure Boot..."
[[ -n "${FERRET_SB_KEY:-}" ]] || fail "FERRET_SB_KEY env var not set"
[[ -f /ferret-sb.der ]] || fail "/ferret-sb.der not found"
mkdir -p /tmp/zodium-sign
printf '%s\n' "${FERRET_SB_KEY}" > /tmp/zodium-sign/private_key.priv
chmod 600 /tmp/zodium-sign/private_key.priv
cp /ferret-sb.der /tmp/zodium-sign/public_key.der
ok "Signing keys installed"

# ── Install all ZFS RPMs ──────────────────────────────────────
info "Installing ZFS RPMs..."
KMOD_RPM="$(printf '%s\n' "${ALL_RPMS[@]}" | grep 'kmod-zfs-' | grep -v debug | grep -v devel | head -1)"
[[ -n "${KMOD_RPM}" ]] || fail "kmod-zfs RPM not found"
dnf install -y "${ALL_RPMS[@]}"
ok "ZFS RPMs installed"

# ── Sign ZFS modules ──────────────────────────────────────────
info "Signing ZFS kmod modules..."
SIGN_FILE="/usr/src/kernels/${KERNEL_VERSION}/scripts/sign-file"
[[ -x "${SIGN_FILE}" ]] || fail "sign-file not found: ${SIGN_FILE}"

for module in /usr/lib/modules/${KERNEL_VERSION}/extra/zfs/*.ko*; do
    final="${module}"
    if [[ "${module}" == *.xz ]]; then
        xz -d --rm "${module}"
        module="${module%.xz}"
        "${SIGN_FILE}" sha256 /tmp/zodium-sign/private_key.priv /tmp/zodium-sign/public_key.der "${module}"
        xz -C crc32 -f "${module}"
        final="${module}.xz"
    elif [[ "${module}" == *.zst ]]; then
        zstd -d --rm "${module}"
        module="${module%.zst}"
        "${SIGN_FILE}" sha256 /tmp/zodium-sign/private_key.priv /tmp/zodium-sign/public_key.der "${module}"
        zstd -f --rm "${module}"
        final="${module}.zst"
    else
        "${SIGN_FILE}" sha256 /tmp/zodium-sign/private_key.priv /tmp/zodium-sign/public_key.der "${module}"
    fi
    ok "Signed: $(basename "${final}")"
done
ok "ZFS modules signed"

# ── Repack kmod RPM with signed modules ───────────────────────
info "Repacking kmod-zfs RPM with signed modules..."
dnf install -y rpmrebuild
ln -sf / /tmp/buildroot
KMOD_PKG="$(rpm -q --queryformat '%{NAME}' kmod-zfs-"${KERNEL_VERSION}" 2>/dev/null | head -1)"
[[ -n "${KMOD_PKG}" ]] || fail "kmod-zfs package not found in RPM DB"

REBUILT_DIR="${WORK_DIR}/rebuilt"
RPMREBUILD_TMPDIR="${REBUILT_DIR}/tmp"
mkdir -p "${REBUILT_DIR}" "${RPMREBUILD_TMPDIR}"
# -n: the rebuilt RPM is unsigned (only the modules inside it are signed),
# and Fedora's rpm now verifies signatures during --test, so the default
# install test can never pass here. Verifying the module signatures below
# is what actually matters.
HOME="${RPMREBUILD_TMPDIR}" rpmrebuild -n --additional=--buildroot=/tmp/buildroot --batch -d "${REBUILT_DIR}" "${KMOD_PKG}"

mapfile -t REBUILT_RPMS < <(find "${REBUILT_DIR}" -type f -name 'kmod-zfs-*.rpm')
[[ ${#REBUILT_RPMS[@]} -gt 0 ]] || fail "rpmrebuild failed to produce signed kmod-zfs RPM"
mv -f "${REBUILT_RPMS[0]}" "${KMOD_RPM}"
ok "kmod-zfs RPM repacked with signed modules"

# ── Verify module signatures ──────────────────────────────────
info "Verifying module signatures..."
for rpm in "${ALL_RPMS[@]}"; do
    VERIFY_DIR="$(mktemp -d)"
    pushd "${VERIFY_DIR}" > /dev/null
    rpm2cpio "${rpm}" | cpio -idm --quiet

    FOUND=0
    while IFS= read -r -d '' mod; do
        FOUND=1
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
    [[ $FOUND -eq 1 ]] && ok "Verified: $(basename "${rpm}")" || true
done
ok "All modules verified signed"

# ── Copy to output ────────────────────────────────────────────
info "Copying RPMs to /output/..."
cp "${ALL_RPMS[@]}" /output/
ok "RPMs copied to /output/"

say ""
say "${MAGENTA}${BOLD}╔══════════════════════════════════════════╗${NC}"
say "${MAGENTA}${BOLD}║   ◆  openzfs build complete             ║${NC}"
say "${MAGENTA}${BOLD}╚══════════════════════════════════════════╝${NC}"
say ""