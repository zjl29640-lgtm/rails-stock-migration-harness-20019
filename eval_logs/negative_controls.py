#!/usr/bin/env python3
"""Stage the reference solution, apply one sabotage patch per
control, and confirm the verifier rejects each for its named
reason. Exits 0 only when every control is rejected."""
import pathlib
import shutil
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
CONTROLS = [
    ("skip_backfill", "migration backfills named states"),
    ("replay_double_decrement", "idempotent replay"),
    ("json_field_rename", "json keeps frozen fields"),
    ("double_release_cancel", "cancel releases stock exactly once"),
]


def stage(dest):
    shutil.copytree(
        ROOT, dest,
        ignore=shutil.ignore_patterns(".git", "__pycache__"),
    )


def run(cmd, cwd):
    return subprocess.run(cmd, cwd=cwd, capture_output=True, text=True)


def main():
    failures = 0
    with tempfile.TemporaryDirectory() as tmp:
        for name, expected in CONTROLS:
            work = pathlib.Path(tmp) / name
            stage(work)
            applied = run(["bash", "solution/solve.sh"], work)
            if applied.returncode != 0:
                print(f"CONTROL {name}: reference apply failed")
                failures += 1
                continue
            patch = ROOT / "eval_logs" / "negative" / f"{name}.patch"
            sabotage = run(["patch", "-p1", "--silent", "-i", str(patch)], work)
            if sabotage.returncode != 0:
                print(f"CONTROL {name}: sabotage patch failed to apply")
                failures += 1
                continue
            result = run(["ruby", "verifier/verify.rb"], work)
            named = any(
                line.startswith("FAIL") and expected in line
                for line in result.stdout.splitlines()
            )
            if result.returncode != 0 and named:
                print(f"CONTROL {name}: rejected as expected "
                      f"(verifier exit {result.returncode}, named check failed)")
            else:
                print(f"CONTROL {name}: NOT rejected "
                      f"(verifier exit {result.returncode}, named={named})")
                failures += 1
    print(f"negative controls: {len(CONTROLS) - failures}/{len(CONTROLS)} rejected")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
