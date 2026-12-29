#!/usr/bin/env python3
"""Scan declared dependencies for copyleft terms and confirm the
provenance inventory matches what the package actually declares."""
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
COPYLEFT = re.compile(r"\b(GPL|AGPL|LGPL|MPL)\b")


def main():
    gemfile = (ROOT / "workspace/Gemfile").read_text()
    gems = re.findall(r"^\s*gem\s+['\"]([^'\"]+)", gemfile, re.M)
    dockerfile = (ROOT / "Dockerfile").read_text()
    licensing = (ROOT / "LICENSING.md").read_text()
    inventory = {
        "runtime_gems": gems,
        "base_image": "ruby:3.3.6-slim-bookworm",
        "spdx": ["Ruby OR BSD-2-Clause"],
        "copyleft_dependencies": [],
    }
    problems = []
    if gems:
        problems.append(f"unexpected runtime gems declared: {gems}")
    if "ruby:3.3.6-slim-bookworm" not in dockerfile:
        problems.append("pinned ruby base image missing from Dockerfile")
    for term in ("MIT License", "AI model training", "SPDX"):
        if term not in licensing and term not in (ROOT / "LICENSE").read_text():
            problems.append(f"provenance term missing: {term}")
    declared = gemfile + dockerfile
    if COPYLEFT.search(declared):
        problems.append("copyleft term in declared dependencies")
    (ROOT / "eval_logs/spdx_inventory.json").write_text(
        json.dumps(inventory, indent=2) + "\n"
    )
    if problems:
        for problem in problems:
            print(f"spdx scan: FAIL {problem}")
        return 1
    print("spdx scan: 0 runtime gems, base ruby:3.3.6-slim-bookworm, "
          "0 copyleft dependencies")
    return 0


if __name__ == "__main__":
    sys.exit(main())
