#!/usr/bin/env python3
"""Source size, duplication, and orphan module audit.

Business source is the Ruby monolith under workspace/ plus the
Python operations package under src/. A Ruby module counts as wired
when its primary constant is referenced from another business file.
A Python module counts as wired when another src module imports it
or the CLI and package entrypoints reach it.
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
PYTHON_ENTRYPOINTS = {"src/__init__.py", "src/__main__.py", "src/cli.py"}
STRUCTURAL = {"end", "}", "]", ")", "else", "ensure", "begin",
              "private", "module_function", "finally:", "try:", "else:",
              "pass", '"""', "))", "),", "})", "return {", "return",
              "raise"}


def ruby_files():
    files = []
    for rel in SOURCE_DIRS:
        files.extend(sorted((ROOT / rel).rglob("*.rb")))
    return files


def python_files():
    return sorted((ROOT / "src").glob("*.py"))


def primary_constant(text):
    match = re.search(r"^(?:class|module) ([A-Z][A-Za-z0-9_]*)", text, re.M)
    return match.group(1) if match else None


def duplicate_rate(texts):
    lines = []
    for text in texts.values():
        for line in text.splitlines():
            stripped = line.strip()
            if not stripped or stripped.startswith("#"):
                continue
            if stripped in STRUCTURAL:
                continue
            lines.append(stripped)
    counts = collections.Counter(lines)
    duplicate_lines = sum(count - 1 for count in counts.values() if count > 1)
    return duplicate_lines / max(len(lines), 1)


def ruby_orphans(texts):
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
    return orphans


def python_orphans(texts):
    orphans = []
    for path in texts:
        rel = str(path.relative_to(ROOT))
        if rel in PYTHON_ENTRYPOINTS:
            continue
        module = path.stem
        pattern = re.compile(
            r"(?:from\s+\.%s\s+import|from\s+src\.%s\s+import|"
            r"import\s+src\.%s\b)" % (module, module, module)
        )
        referenced = any(
            other != path and pattern.search(other_text)
            for other, other_text in texts.items()
        )
        if not referenced:
            orphans.append(rel)
    return orphans


def duplicate_files():
    hashes = {}
    duplicates = []
    for path in ROOT.rglob("*"):
        if ".git" in path.parts or not path.is_file():
            continue
        if path.suffix not in (".rb", ".py", ".sql", ".sh", ".json"):
            continue
        if path.name == "SHA256SUMS":
            continue
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        if digest in hashes:
            duplicates.append(
                "%s duplicates %s" % (path.relative_to(ROOT), hashes[digest]))
        else:
            hashes[digest] = str(path.relative_to(ROOT))
    return duplicates


def main():
    rb_files = ruby_files()
    py_files = python_files()
    rb_texts = {path: path.read_text(encoding="utf-8") for path in rb_files}
    py_texts = {path: path.read_text(encoding="utf-8") for path in py_files}
    rb_bytes = sum(len(text.encode("utf-8")) for text in rb_texts.values())
    py_bytes = sum(len(text.encode("utf-8")) for text in py_texts.values())
    rb_rate = duplicate_rate(rb_texts)
    py_rate = duplicate_rate(py_texts)
    orphans = ruby_orphans(rb_texts) + python_orphans(py_texts)
    duplicates = duplicate_files()

    print("ruby_src_files: %d" % len(rb_files))
    print("ruby_src_bytes: %d" % rb_bytes)
    print("python_src_files: %d" % len(py_files))
    print("python_src_bytes: %d" % py_bytes)
    print("src_files: %d" % (len(rb_files) + len(py_files)))
    print("src_bytes: %d" % (rb_bytes + py_bytes))
    print("ruby_duplicate_line_rate: %.4f" % rb_rate)
    print("python_duplicate_line_rate: %.4f" % py_rate)
    print("orphan_modules: %s" % orphans)
    print("duplicate_files: %s" % duplicates)
    ok = (len(rb_files) >= 12 and rb_bytes >= 52 * 1024
          and len(py_files) >= 12 and py_bytes >= 52000
          and rb_rate <= 0.20 and py_rate <= 0.20
          and not orphans and not duplicates)
    print("callgraph check: %s" % ("PASS" if ok else "FAIL"))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
