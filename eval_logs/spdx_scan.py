#!/usr/bin/env python3
"""Inventory pinned gems against the licence rules.

With --out-dir the inventory JSON is written there. Without it the
scan is read only and prints a summary, so checkpoint verification
never rewrites a file that is already in the checksum manifest.
"""
import argparse
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]

GEM_LICENCES = {
    "pg": "BSD-2-Clause",
    "redis": "MIT",
    "redis-client": "MIT",
    "connection_pool": "MIT",
    "puma": "BSD-3-Clause",
    "nio4r": "MIT OR BSD-2-Clause",
    "rack": "MIT",
    "rack-test": "MIT",
}
DIRECT = ("pg", "redis", "puma", "rack", "rack-test")
PYTHON_LICENCES = {
    "asn1crypto": "MIT",
    "pg8000": "BSD-3-Clause",
    "python-dateutil": "Apache-2.0 OR BSD-3-Clause",
    "redis": "MIT",
    "scramp": "BSD-3-Clause",
    "tzdata": "Apache-2.0",
}
DIRECT_PYTHON = ("pg8000", "redis")
COPYLEFT = re.compile(r"\b(GPL|AGPL|LGPL)\b")


def pinned_gems():
    lock = (ROOT / "workspace/Gemfile.lock").read_text(encoding="utf-8")
    specs = {}
    in_specs = False
    for line in lock.splitlines():
        if line.strip() == "specs:":
            in_specs = True
            continue
        if in_specs:
            match = re.match(r"^    ([A-Za-z0-9_\-]+) \(([^)]+)\)$", line)
            if match:
                specs[match.group(1)] = match.group(2)
            elif line and not line.startswith(" "):
                break
    return specs


def pinned_python():
    lock_path = ROOT / "requirements.lock"
    if not lock_path.exists():
        return {}
    specs = {}
    for line in lock_path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        match = re.match(r"^([A-Za-z0-9_\-]+)==([^\s;]+)$", line)
        if match:
            specs[match.group(1)] = match.group(2)
    return specs


def direct_gems():
    gemfile = (ROOT / "workspace/Gemfile").read_text(encoding="utf-8")
    return re.findall(r'^gem "([^"]+)"', gemfile, re.M)


def build_inventory():
    pinned = pinned_gems()
    pinned_py = pinned_python()
    declared_direct = direct_gems()
    table = []
    for name in sorted(pinned):
        table.append({
            "component": name,
            "version": pinned[name],
            "spdx": GEM_LICENCES.get(name, "unknown"),
            "direct": name in DIRECT,
            "ecosystem": "ruby",
        })
    for name in sorted(pinned_py):
        table.append({
            "component": name,
            "version": pinned_py[name],
            "spdx": PYTHON_LICENCES.get(name, "unknown"),
            "direct": name in DIRECT_PYTHON,
            "ecosystem": "python",
        })
    table.extend([
        {"component": "Ruby", "version": "3.3.6",
         "spdx": "Ruby OR BSD-2-Clause", "direct": False, "ecosystem": "runtime"},
        {"component": "postgres image", "version": "16.4-alpine",
         "spdx": "PostgreSQL", "direct": False, "ecosystem": "image"},
        {"component": "redis image", "version": "7.2-alpine",
         "spdx": "BSD-3-Clause", "direct": False, "ecosystem": "image"},
        {"component": "ruby base image", "version": "3.3.6-slim-bookworm",
         "spdx": "Ruby OR BSD-2-Clause", "direct": False, "ecosystem": "runtime"},
    ])
    unknown = [name for name in pinned if name not in GEM_LICENCES]
    unknown += [name for name in pinned_py if name not in PYTHON_LICENCES]
    copyleft = [row["component"] for row in table
                if COPYLEFT.search(row["spdx"])]
    licence = (ROOT / "LICENSE").read_text(encoding="utf-8")
    report = {
        "version": "3.0.0",
        "ruby": "3.3.6",
        "direct_dependencies": [
            "%s %s" % (name, pinned[name]) for name in DIRECT if name in pinned
        ],
        "declared_in_gemfile": declared_direct,
        "python_direct_dependencies": [
            "%s==%s" % (name, pinned_py[name])
            for name in DIRECT_PYTHON if name in pinned_py
        ],
        "python_pinned_dependencies": [
            "%s==%s" % (name, pinned_py[name]) for name in sorted(pinned_py)
        ],
        "pinned_dependencies": [
            "%s %s" % (name, pinned[name]) for name in sorted(pinned)
        ],
        "root_licence": "MIT" if "MIT License" in licence else "unknown",
        "copyleft_hits": copyleft,
        "unknown_licences": unknown,
        "spdx_table": table,
    }
    ok = (not copyleft and not unknown
          and report["root_licence"] == "MIT"
          and set(DIRECT) <= set(pinned)
          and set(declared_direct) == set(DIRECT)
          and set(DIRECT_PYTHON) <= set(pinned_py))
    return report, ok


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("--out-dir", default=None)
    args = parser.parse_args(argv)
    report, ok = build_inventory()
    if args.out_dir:
        out_dir = pathlib.Path(args.out_dir)
        out_dir.mkdir(parents=True, exist_ok=True)
        (out_dir / "spdx_inventory.json").write_text(
            json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print("pinned gems: %s" % report["pinned_dependencies"])
    print("pinned python: %s" % report["python_pinned_dependencies"])
    print("root licence: %s, copyleft hits: %s, unknown: %s"
          % (report["root_licence"], report["copyleft_hits"],
             report["unknown_licences"]))
    print("spdx scan: %s" % ("PASS" if ok else "FAIL"))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
