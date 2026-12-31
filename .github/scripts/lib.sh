#!/usr/bin/env bash
# shellcheck disable=SC2034 # the colors and variables are for the recipes
# ================================================================
#  lib.sh — what every recipe sources first
#
#  A recipe runs in a fresh container of the image the modules are
#  for, as
#
#      bash build.sh describe     say what it would build, and from what
#      bash build.sh build        build it into /output
#
#  describe runs the recipe's first part, up to describe_done: it
#  looks up versions and records them. build runs the same lines and
#  then the rest, so the two cannot drift apart. kmods.py builds a
#  driver again only when its description changed.
#
#    describe_source ID           what it is built from
#    describe_rpms NAME...        the packages it makes, by name; a
#                                 number that moves can be [0-9]*
#    describe_dnf PACKAGE...      packages built from, or passed on, as
#                                 dnf resolves them now
#    describe_done                the end of the describe part
#    build_deps PACKAGE...        installs what the build needs. A
#                                 -devel one is a library it links to,
#                                 whose new version is a new build
#    latest_release OWNER/REPO    the tag of GitHub's latest release
#    latest_version_tag URL       the highest plain version tag
#    describe_tag URL TAG         the commit a tag points to
#    describe_head URL            the commit of the default branch
#    need_git                     installs git if the image has none
#
#  HELPERS is part of every description: raise it when a change here
#  changes what is built.
# ================================================================

set -Eeuo pipefail
shopt -s inherit_errexit
HELPERS=1

MODE="${1:-}"
[[ "$MODE" == "describe" || "$MODE" == "build" ]] \
    || { echo "usage: $0 describe|build" >&2; exit 2; }

# ── Styling ───────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; MAGENTA='\033[0;35m'; BOLD='\033[1m'; NC='\033[0m'

# shellcheck disable=SC2059 # the colors in the text are escapes
say()  { printf "$@"; printf '\n'; }
info() { say "${CYAN}◈${NC}  $*"; }
ok()   { say "${GREEN}◆${NC}  $*"; }
warn() { say "${YELLOW}◇${NC}  $*"; }
fail() { say "${RED}⦻${NC}  $*" >&2; exit 1; }

# ── Kernel ────────────────────────────────────────────────────
# Nothing is upgraded in this container: a module must be built for
# the kernel in the base image, which is the kernel the images ship,
# and not for whatever Fedora published after it.
KERNEL_VERSION="$(rpm -q kernel \
    --queryformat '%{VERSION}-%{RELEASE}.%{ARCH}\n' \
    | sort -V | tail -1)"
[[ -n "$KERNEL_VERSION" ]] || fail "Could not detect kernel version"
ok "Kernel version: ${KERNEL_VERSION}"

# ── Describing ────────────────────────────────────────────────
_describe() {
    [[ "$MODE" == "describe" ]] || return 0
    printf '%s\t%s\n' "$1" "$2" >> "${DESCRIBE_OUT:?DESCRIBE_OUT is not set}"
}

describe_source() { _describe source "$1"; }

describe_rpms() {
    local name
    for name in "$@"; do _describe rpms "$name"; done
}

describe_dnf() {
    [[ "$MODE" == "describe" ]] || return 0
    local package urls url file
    for package in "$@"; do
        urls="$(dnf download --url --arch x86_64 --arch noarch "$package")" \
            || fail "dnf cannot find ${package}"
        # The file's name alone: which mirror has it says nothing.
        url="$(grep -E '\.rpm$' <<< "$urls" | grep -v '\.src\.rpm$' | head -1 || true)"
        file="${url##*/}"
        [[ -n "$file" ]] || fail "dnf finds nothing for ${package}"
        describe_source "dnf:${file}"
    done
}

describe_done() {
    [[ "$MODE" == "describe" ]] || return 0
    _describe kernel "$KERNEL_VERSION"
    _describe helpers "$HELPERS"
    exit 0
}

build_deps() {
    if [[ "$MODE" == "build" ]]; then
        info "Installing build dependencies..."
        dnf install -y --setopt=install_weak_deps=False "$@"
        ok "Build dependencies installed"
        return
    fi
    local package found
    for package in "$@"; do
        [[ "$package" == *-devel ]] || continue
        # A name may only be something another package provides.
        found="$(dnf repoquery -q --latest-limit=1 --arch x86_64 --arch noarch \
            --qf '%{name}-%{version}\n' --whatprovides "$package")"
        [[ -n "$found" ]] || fail "dnf finds nothing for ${package}"
        describe_source "lib:$(sort <<< "$found" | head -1)"
    done
}

# ── Where the source is ───────────────────────────────────────
need_git() {
    command -v git > /dev/null \
        || dnf install -y -q --setopt=install_weak_deps=False git-core >&2
}

# Resolved via the /releases/latest redirect rather than the REST API:
# unauthenticated API calls from shared CI runners are rate limited
# (403), and this needs no token.
latest_release() {
    local url
    url="$(curl -fsSI --retry 5 --retry-connrefused -o /dev/null -w '%{redirect_url}' \
        "https://github.com/$1/releases/latest")"
    [[ "$url" == */tag/* ]] || fail "Could not detect the latest release of $1"
    printf '%s\n' "${url##*/tag/}"
}

# v1.2.3 or 1.2.3, no pre-release: some projects tag releases without
# publishing GitHub releases. Prints nothing when there is none.
latest_version_tag() {
    need_git
    local refs
    refs="$(git ls-remote --tags --refs "$1")" || fail "Could not list the tags of $1"
    cut -d/ -f3 <<< "$refs" \
        | { grep -E '^v?[0-9]+(\.[0-9]+)*$' || true; } | sort -V | tail -1
}

# An annotated tag has a second line, ending in ^{}, that names the
# commit; it sorts last.
describe_tag() {
    [[ "$MODE" == "describe" ]] || return 0
    need_git
    local refs
    refs="$(git ls-remote "$1" "refs/tags/$2" "refs/tags/$2^{}")" || fail "Could not read $1"
    [[ -n "$refs" ]] || fail "$1 has no tag $2"
    describe_source "git:$1 $2 $(tail -1 <<< "$refs" | cut -f1)"
}

describe_head() {
    [[ "$MODE" == "describe" ]] || return 0
    need_git
    local ref
    ref="$(git ls-remote "$1" HEAD)" || fail "Could not read $1"
    [[ -n "$ref" ]] || fail "$1 has no default branch"
    describe_source "git:$1 $(cut -f1 <<< "$ref")"
}
