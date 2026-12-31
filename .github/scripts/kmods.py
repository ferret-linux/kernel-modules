#!/usr/bin/env python3
"""Decide which drivers a run builds, and record what it published.

Every recipe describes what it would build and from what (lib.sh's describe
mode). This script fingerprints each description and compares it with the
manifest, which is committed beside the repodata and says what is published:

  plan      which drivers to build, and why
  finalize  the manifest once a run's builds are added, their files renamed to
            the names they are published under
  listed    the files the repodata lists
  prune     the published files that nothing needs any more

A published file carries a piece of its checksum in its name and never changes.
Each driver keeps its last build for two kernels, so an image that began before
Fedora's kernel moved on still finds the modules for the one it has. A file that
was replaced stays for a day, for whoever still reads the older repodata.

The manifest:

  {"version": 1,
   "drivers": {"evdi": [{"kernel": ..., "fingerprint": ..., "recipe": ...,
                         "source": [...], "assets": {file name: asset}}, ...]},
   "retired": {asset: the time it was replaced}}

Standard library only; the tests are in test_kmods.py.
"""

import argparse
import fnmatch
import hashlib
import json
import re
import shutil
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

KERNELS = 2
KEEP_FOR = timedelta(days=1)


# --- descriptions -----------------------------------------------------------

def parse_describe(text):
    """A description: tab-separated lines of a kind and its value."""
    d = {"kernel": "", "recipe": "", "helpers": "", "source": [], "rpms": []}
    for lineno, line in enumerate(text.splitlines(), 1):
        if not line.strip():
            continue
        kind, tab, value = line.partition("\t")
        if not tab or not value or "\t" in value or kind not in d:
            raise ValueError(f"line {lineno}: cannot read {line!r}")
        if isinstance(d[kind], list):
            d[kind].append(value)
        elif d[kind]:
            raise ValueError(f"line {lineno}: a second {kind} line")
        else:
            d[kind] = value
    for kind, value in d.items():
        if not value:
            raise ValueError(f"has no {kind} line")
    d["source"].sort()
    return d


def fingerprint(d):
    return hashlib.sha256(json.dumps(d, sort_keys=True).encode()).hexdigest()


# --- planning ---------------------------------------------------------------

def reasons(entries, d):
    if not entries:
        return ["new driver"]
    prev = next((e for e in entries if e["kernel"] == d["kernel"]), None)
    if prev is None:
        return [f"new kernel: {entries[0]['kernel']} → {d['kernel']}"]
    why = [f"source: {s}" for s in d["source"] if s not in prev["source"]]
    if prev["recipe"] != d["recipe"]:
        why.append("recipe changed")
    return why or ["build inputs changed"]


def plan(manifest, describes, forced=(), known=()):
    """known is every driver with a recipe. One of them without a description
    (its source could not be reached) is left as it is, and reported."""
    known = known or describes.keys()
    kernels = {d["kernel"] for d in describes.values()}
    if len(kernels) != 1:
        raise ValueError(f"the drivers were described for different kernels: {sorted(kernels)}")
    unknown = set(forced) - set(known)
    if unknown:
        raise ValueError(f"no such driver: {', '.join(sorted(unknown))}")
    drivers = {}
    for name, d in sorted(describes.items()):
        entries = manifest["drivers"].get(name, [])
        built = any(e["fingerprint"] == fingerprint(d) for e in entries)
        if built and name not in forced:
            continue
        drivers[name] = {"describe": d, "reasons": ["forced"] if built else reasons(entries, d)}
    return {"kernel": kernels.pop(), "drivers": drivers, "known": sorted(known),
            "undescribed": sorted(set(known) - describes.keys())}


def summary(p):
    rows = [f"| {name} | **left alone: could not be described** |" for name in p["undescribed"]]
    if not rows and not p["drivers"]:
        return f"Nothing to build for {p['kernel']}."
    rows += [f"| {name} | {'; '.join(v['reasons'])} |" for name, v in sorted(p["drivers"].items())]
    return "\n".join([f"For {p['kernel']}:", "", "| Driver | Why |", "| --- | --- |", *rows])


# --- publishing -------------------------------------------------------------

def asset_name(filename, sha256_hex):
    """The name a signed file is published under, spelled as GitHub serves it."""
    stem = filename.removesuffix(".rpm").replace("^", "-")
    return f"{re.sub(r'[^A-Za-z0-9._-]', '.', stem)}.{sha256_hex[:8]}.rpm"


def mismatch(patterns, names):
    """What is wrong with a build that made the packages names: a pattern
    nothing matches, or a package no pattern names. Empty when all is well."""
    problems = [f"missing: {p}" for p in patterns if not fnmatch.filter(names, p)]
    problems += [f"not described: {n}" for n in names if not any(fnmatch.fnmatchcase(n, p) for p in patterns)]
    return problems


def named(manifest):
    """Every asset an entry of the manifest names."""
    return {a for entries in manifest["drivers"].values() for e in entries for a in e["assets"].values()}


def finalize(manifest, p, built, now):
    """The manifest this run publishes, and the planned drivers without a build.

    built maps a driver to {file name: sha256} of its signed files. A driver
    that failed keeps its entries. One whose recipe is gone is dropped."""
    drivers, failed = {}, []
    for name in p["known"]:
        entries = manifest["drivers"].get(name, [])
        if name in p["drivers"]:
            files = built.get(name)
            if files:
                d = p["drivers"][name]["describe"]
                entry = {"kernel": d["kernel"], "fingerprint": fingerprint(d), "recipe": d["recipe"],
                         "source": d["source"], "assets": {f: asset_name(f, s) for f, s in files.items()}}
                entries = [entry, *(e for e in entries if e["kernel"] != d["kernel"])][:KERNELS]
            else:
                failed.append(name)
        if entries:
            drivers[name] = entries
    new = {"version": 1, "drivers": drivers, "retired": {}}
    live = named(new)
    new["retired"] = {a: t for a, t in manifest["retired"].items()
                      if a not in live and now - datetime.fromisoformat(t) <= KEEP_FOR}
    for a in named(manifest) - live:
        new["retired"][a] = now.isoformat(timespec="seconds")
    return new, failed


def listed(manifest):
    """The assets the repodata lists. Two kernels' builds may hold the same
    version of a companion package: only the newest build's is listed."""
    out = []
    for entries in manifest["drivers"].values():
        seen = set()
        for e in entries:
            out += [a for f, a in e["assets"].items() if f not in seen]
            seen |= e["assets"].keys()
    return sorted(out)


def prune(manifest, assets, now):
    """Assets that no entry names, neither replaced nor uploaded in the last day.

    assets is GitHub's list, each with a name and created_at. One that was
    uploaded by a run that then failed was never in a manifest at all."""
    live = named(manifest)
    doomed = []
    for a in assets:
        since = max(datetime.fromisoformat(t.replace("Z", "+00:00"))
                    for t in (a["created_at"], manifest["retired"].get(a["name"], a["created_at"])))
        if a["name"].endswith(".rpm") and a["name"] not in live and now - since > KEEP_FOR:
            doomed.append(a["name"])
    return sorted(doomed)


# --- command line -----------------------------------------------------------

def load_manifest(path):
    path = Path(path)
    if not path.exists():
        return {"version": 1, "drivers": {}, "retired": {}}
    manifest = json.loads(path.read_text())
    if manifest.get("version") != 1:
        sys.exit(f"{path}: cannot read version {manifest.get('version')!r}")
    return manifest


def save(path, data):
    Path(path).write_text(json.dumps(data, indent=1, sort_keys=True, ensure_ascii=False) + "\n")


def sha256(path):
    with open(path, "rb") as fh:
        return hashlib.file_digest(fh, "sha256").hexdigest()


def cmd_plan(args):
    describes = {}
    for tsv in sorted(Path(args.describe_dir).glob("*.tsv")):
        try:
            describes[tsv.stem] = parse_describe(tsv.read_text())
        except ValueError as err:
            sys.exit(f"{tsv.stem}: {err}")
    if not describes:
        sys.exit("no descriptions to plan from")
    forced = [n for n in re.split(r"[,\s]+", args.force) if n]
    if forced == ["all"]:
        forced = list(describes)
    try:
        known = [recipe.parent.name for recipe in Path(args.recipes).glob("*/build.sh")]
        p = plan(load_manifest(args.manifest), describes, forced, known)
    except ValueError as err:
        sys.exit(str(err))
    save(args.out, p)
    print(summary(p))


def cmd_check(args):
    d = json.loads(Path(args.plan).read_text())["drivers"][args.driver]["describe"]
    names = [line.strip() for line in sys.stdin if line.strip()]
    problems = mismatch(d["rpms"], names)
    if problems:
        sys.exit("\n".join(problems))
    print("exactly the packages described:", *sorted(names), sep="\n  ")


def cmd_finalize(args):
    # Each driver's files are in a folder of its own, so two that name a file
    # alike can't take each other's.
    built = {folder.name: {f.name: sha256(f) for f in sorted(folder.glob("*.rpm"))}
             for folder in Path(args.rpms).iterdir() if folder.is_dir()}
    p = json.loads(Path(args.plan).read_text())
    manifest, failed = finalize(load_manifest(args.manifest), p, built, datetime.now(timezone.utc))
    out = Path(args.assets)
    out.mkdir(parents=True, exist_ok=True)
    for name in p["drivers"].keys() - set(failed):
        for f, asset in manifest["drivers"][name][0]["assets"].items():
            shutil.move(Path(args.rpms) / name / f, out / asset)
    save(args.out, manifest)
    print(*failed)


def cmd_listed(args):
    print(*listed(load_manifest(args.manifest)), sep="\n")


def cmd_prune(args):
    assets = json.loads(Path(args.assets).read_text())
    for name in prune(load_manifest(args.manifest), assets, datetime.now(timezone.utc)):
        print(name)


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = ap.add_subparsers(required=True)

    def command(name, func, *options):
        sp = sub.add_parser(name)
        for option in options:
            sp.add_argument(f"--{option}", required=True)
        sp.set_defaults(func=func)
        return sp

    command("plan", cmd_plan, "manifest", "recipes", "describe-dir", "out").add_argument("--force", default="")
    command("check", cmd_check, "plan", "driver")
    command("finalize", cmd_finalize, "manifest", "plan", "rpms", "assets", "out")
    command("listed", cmd_listed, "manifest")
    command("prune", cmd_prune, "manifest", "assets")
    args = ap.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
