#!/usr/bin/env bash
# ================================================================
#  publish-test.sh — run after run of the real publish.sh and
#  kmods.py, against a pretend GitHub: gh is a folder of files, the
#  website a git repository on this disk. Whenever a file is deleted
#  or the repodata is pushed, everything the published repodata names
#  must be there to download.
#
#  Needs createrepo_c, rpmbuild, gpg, jq, git and zstd. test.sh runs
#  it in a container that has them.
# ================================================================
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"
# On another filesystem than the work folder, as on a runner.
rpms="$(mktemp -d -p /dev/shm)"
trap 'rm -rf "$T" "$rpms"' EXIT
export T GNUPGHOME="$T/gnupg" GITHUB_REPOSITORY=reynard-linux/kernel-modules
export GIT_CONFIG_GLOBAL="$T/gitconfig"
mkdir -p "$T/bin" "$T/release" "$T/recipes" "$GNUPGHOME"
chmod 700 "$GNUPGHOME"
git config --global user.name test
git config --global user.email test@example.invalid
git config --global init.defaultBranch main
gpg --batch --quiet --passphrase '' --quick-generate-key test default default never 2> /dev/null

fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }

# What the published repodata names, read from the website as pushed.
cat > "$T/bin/served" <<'S'
#!/usr/bin/env bash
set -euo pipefail
dir="$(mktemp -d)"
git -C "$T/website.git" archive main repo/kmods 2> /dev/null | tar -x -C "$dir" || exit 0
cat "$dir"/repo/kmods/x86_64/repodata/*primary.xml.zst 2> /dev/null | zstd -dc \
    | grep -oP '<location [^>]*href="\K[^"]*' | sort || true
rm -rf "$dir"
S
cat > "$T/bin/all-there" <<'S'
#!/usr/bin/env bash
for asset in $(served); do
    [[ -f "$T/release/$asset" ]] || { echo "$asset: listed but gone ($*)" >> "$T/gaps"; }
done
S
cat > "$T/bin/gh" <<'S'
#!/usr/bin/env bash
set -euo pipefail
call="$1 $2"
all-there "before gh $call"
case "$call" in
    "release view") [[ -f "$T/created" ]] ;;
    "release create") touch "$T/created" ;;
    "release upload")
        for f in "$@"; do
            [[ "$f" == *.rpm ]] || continue
            [[ ! -e "$T/release/${f##*/}" ]] || { echo "asset exists: $f" >&2; exit 1; }
            cp "$f" "$T/release/"
        done ;;
    "release download")
        while (($#)); do
            case "$1" in
                --dir) to="$2" ;;
                --pattern) cp "$T/release/$2" "$to/" ;;
            esac
            shift
        done ;;
    "release delete-asset") rm "$T/release/$4" ;;
    api\ *)
        [[ "$*" == *assets* ]] || { echo 1; exit; }
        for f in "$T"/release/*.rpm; do
            jq -n --arg n "${f##*/}" --arg d "$(date -u -r "$f" +%Y-%m-%dT%H:%M:%SZ)" '{name: $n, created_at: $d}'
        done ;;
    *) echo "gh $*?" >&2; exit 1 ;;
esac
all-there "after gh $call"
S
chmod +x "$T"/bin/*
export PATH="$T/bin:$PATH"

git init -q --bare "$T/website.git"
git clone -q "$T/website.git" "$T/other" 2> /dev/null
echo hello > "$T/other/index.html"
git -C "$T/other" add . && git -C "$T/other" commit -qm start && git -C "$T/other" push -q
# reynard-linux/packages, pushing at the worst moment: just before us.
printf '#!/usr/bin/env bash\ngit -C "$T/other" pull -q --rebase\ndate +%%N >> "$T/other/index.html"\ngit -C "$T/other" commit -qam packages\ngit -C "$T/other" push -q\n' > "$T/bin/packages-publishes"
chmod +x "$T/bin/packages-publishes"

# rpm NAME VERSION: a real, small RPM. Each build of one differs.
rpm_for() {
    printf 'Name: %s\nVersion: %s\nRelease: 1\nSummary: t\nLicense: t\nBuildArch: noarch\n%%description\n%s\n%%files\n' \
        "$1" "$2" "$RANDOM$RANDOM$RANDOM" > "$T/x.spec"
    rpmbuild -bb --quiet --define "_topdir $T/rpmbuild" --define "_rpmdir $3" \
        --define '_rpmfilename %%{NAME}-%%{VERSION}-%%{RELEASE}.%%{ARCH}.rpm' "$T/x.spec" > /dev/null 2>&1
}

# run KERNEL "driver version"...: describe, plan, build, publish. A driver
# named in BREAK does not build, one in AWAY can't be described.
run() {
    local kernel="$1" d v status=0; shift
    rm -rf "$T/describe" "${rpms:?}"/* "$T/site" "$T/recipes"; mkdir -p "$T/describe" "$rpms"
    for d in "$@"; do
        v="${d#* }" d="${d% *}"
        mkdir -p "$T/recipes/$d" && touch "$T/recipes/$d/build.sh"
        [[ " ${AWAY:-} " == *" $d "* ]] \
            || printf 'recipe\tr\nhelpers\t1\nkernel\t%s\nsource\t%s\nrpms\tkmod-%s-%s\nrpms\t%s\n' \
                "$kernel" "$v" "$d" "$kernel" "$d" > "$T/describe/$d.tsv"
    done
    git clone -q "$T/website.git" "$T/site"
    python3 "$here/kmods.py" plan --recipes "$T/recipes" --manifest "$T/site/repo/kmods/x86_64/manifest.json" \
        --describe-dir "$T/describe" --out "$T/plan.json" > "$T/summary"
    PLANNED="$(jq -r '.drivers | keys | join(" ")' "$T/plan.json")"
    [[ -n "$PLANNED" ]] || return 0
    for d in $PLANNED; do
        [[ " ${BREAK:-} " != *" $d "* ]] || continue
        v="$(jq -r --arg d "$d" '.drivers[$d].describe.source[0]' "$T/plan.json")"
        mkdir -p "$rpms/$d"
        rpm_for "kmod-$d-$kernel" "$v" "$rpms/$d"
        rpm_for "$d" "$v" "$rpms/$d"
        rpm -qp --qf '%{NAME}\n' "$rpms/$d"/*.rpm \
            | python3 "$here/kmods.py" check --plan "$T/plan.json" --driver "$d" > /dev/null
    done
    [[ -z "${RACE:-}" ]] || packages-publishes
    "$here/publish.sh" "$T/plan.json" "$rpms" "$T/site" > "$T/log" 2>&1 || status=$?
    all-there "after publishing"
    [[ ! -e "$T/gaps" ]] || { cat "$T/gaps" "$T/log"; fail "listed files were missing"; }
    return "$status"
}
lists() { grep -q "^$1" <<< "$(served)" || { cat "$T/log"; fail "the repodata does not list $1"; }; }
lists_not() { ! grep -q "^$1" <<< "$(served)" || fail "the repodata lists $1"; }
age() { touch -d "2 days ago" "$T"/release/*.rpm; }

run 1 "a 1.0" "b 1.0" || { cat "$T/log"; fail "first run"; }
lists kmod-a-1-1.0; lists kmod-b-1-1.0; lists b-1.0
ok "the first run publishes everything"

before="$(served)"
run 1 "a 1.0" "b 1.0"
[[ -z "$PLANNED" && "$before" == "$(served)" ]] || fail "built again: $PLANNED"
ok "nothing changed, nothing built"

kept="$(served | grep '^kmod-b')"
run 1 "a 1.1" "b 1.0" || { cat "$T/log"; fail "update"; }
[[ "$PLANNED" == a ]] || fail "built $PLANNED, not a"
lists kmod-a-1-1.1; lists_not kmod-a-1-1.0; lists "$kept"
[[ -n "$(find "$T/release" -name 'kmod-a-1-1.0*')" ]] || fail "the replaced file went at once"
ok "only the driver that changed is built, and its old file stays for now"

RACE=1 run 2 "a 1.1" "b 1.0" || { cat "$T/log"; fail "new kernel"; }
[[ "$PLANNED" == "a b" ]] || fail "a new kernel built $PLANNED"
lists kmod-a-1-1.1; lists kmod-a-2-1.1; lists kmod-b-1-1.0; lists kmod-b-2-1.0
grep -q '[0-9]' <<< "$(git -C "$T/website.git" show main:index.html)" || fail "packages' own push was lost"
ok "a new kernel is added beside the last one, even while packages publishes"

if BREAK=a run 3 "a 1.1" "b 1.0"; then fail "a failed build did not fail the run"; fi
grep -q 'failed to build.*: a$' "$T/log" || { cat "$T/log"; fail "the failed driver is not named"; }
lists kmod-a-2-1.1; lists_not kmod-a-3; lists kmod-b-3-1.0; lists_not kmod-b-1-
ok "a driver that fails keeps what it had, and the other goes out"

before="$(served)"
if BREAK="a" run 3 "a 1.1" "b 1.0"; then fail "a failed build did not fail the run"; fi
[[ "$before" == "$(served)" && "$PLANNED" == a ]] || fail "a failed retry changed something"
ok "when nothing builds, nothing changes"

AWAY=b run 3 "a 1.1" "b 1.0" || { cat "$T/log"; fail "retry"; }
[[ "$PLANNED" == a ]] || fail "planned $PLANNED"
lists kmod-a-3-1.1; lists kmod-b-3-1.0; grep -q 'b.*could not be described' "$T/summary" || fail "b is not reported"
ok "the next run builds it, and leaves alone one whose source is away"

# Two days on, what was replaced goes with the next publish.
age
python3 - "$T" <<'P'
import json, subprocess, sys
site = sys.argv[1] + "/other"
subprocess.run(["git", "-C", site, "pull", "-q", "--rebase"], check=True)
path = site + "/repo/kmods/x86_64/manifest.json"
m = json.load(open(path))
assert m["retired"], "nothing was noted as replaced"
m["retired"] = {a: "2020-01-01T00:00:00+00:00" for a in m["retired"]}
json.dump(m, open(path, "w"))
subprocess.run(["git", "-C", site, "commit", "-qam", "older"], check=True)
subprocess.run(["git", "-C", site, "push", "-q"], check=True)
P
run 3 "a 1.2" "b 1.0" || { cat "$T/log"; fail "prune run"; }
[[ -z "$(find "$T/release" -name 'kmod-a-1-*')" ]] || fail "old files are still there"
[[ -n "$(find "$T/release" -name 'kmod-a-3-1.1*')" ]] || fail "a file replaced just now is gone"
ok "old files go after a day, one replaced just now stays"

run 3 "b 1.0"
[[ -z "$PLANNED" ]] || fail "removing a recipe built $PLANNED"
run 3 "b 1.1" || { cat "$T/log"; fail "after removing a"; }
lists_not kmod-a; lists kmod-b-3-1.1
ok "a removed driver leaves the repository with the next publish"
