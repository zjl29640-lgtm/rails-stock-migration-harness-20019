#!/usr/bin/env python3
"""Source size, duplication, and orphan module audit.

Business source is workspace/app plus config, db, and bin Ruby
files. A module counts as wired when its primary constant is
referenced from another business file, the boot loader, the seed
entrypoint, or the server entrypoint.
"""
import collections
import hashlib
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
SOURCE_DIRS = ["workspace/app", "workspace/config", "workspace/db",
               "workspace/bin"]
ENTRYPOINTS = {"workspace/app/boot.rb", "workspace/bin/server.rb",
               "workspace/db/seeds.rb"}


def source_files():
    files = []
    for rel in SOURCE_DIRS:
        files.extend(sorted((ROOT / rel).rglob("*.rb")))
    return files


def primary_constant(text):
    match = re.search(r"^(?:class|module) ([A-Z][A-Za-z0-9_]*)", text, re.M)
    return match.group(1) if match else None


def main():
    files = source_files()
    texts = {path: path.read_text(encoding="utf-8") for path in files}
    total_bytes = sum(len(text.encode("utf-8")) for text in texts.values())
    structural = {"end", "}", "]", ")", "else", "ensure", "begin",
                  "private", "module_function"}
    lines = []
    for text in texts.values():
        for line in text.splitlines():
            stripped = line.strip()
            if not stripped or stripped.startswith("#"):
                continue
            if stripped in structural:
                continue
            lines.append(stripped)
    counts = collections.Counter(lines)
    duplicate_lines = sum(count - 1 for count in counts.values() if count > 1)
    duplicate_rate = duplicate_lines / max(len(lines), 1)

    orphans = []
    for path, text in texts.items():
        rel = str(path.relative_to(ROOT))
        if rel in ENTRYPOINTS:
            continue
        constant = primary_constant(text)
        if constant is None:
            orphans.append(rel)
            continue
        pattern = re.compile(r"\b%s\b" % re.escape(constant))
        referenced = any(
            other != path and pattern.search(other_text)
            for other, other_text in texts.items()
        )
        if not referenced:
            orphans.append(rel)

    hashes = {}
    duplicate_files = []
    for path in ROOT.rglob("*"):
        if ".git" in path.parts or not path.is_file():
            continue
        if path.suffix not in (".rb", ".py", ".sql", ".sh", ".json"):
            continue
        if path.name == "SHA256SUMS":
            continue
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        if digest in hashes:
            duplicate_files.append(
                "%s duplicates %s" % (path.relative_to(ROOT), hashes[digest]))
        else:
            hashes[digest] = str(path.relative_to(ROOT))

    print("src_files: %d" % len(files))
    print("src_bytes: %d" % total_bytes)
    print("duplicate_line_rate: %.4f" % duplicate_rate)
    print("orphan_modules: %s" % orphans)
    print("duplicate_files: %s" % duplicate_files)
    ok = (len(files) >= 12 and total_bytes >= 52 * 1024
          and duplicate_rate <= 0.20 and not orphans
          and not duplicate_files)
    print("callgraph check: %s" % ("PASS" if ok else "FAIL"))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
