#!/usr/bin/env python3
"""Stage the reference solution, apply one sabotage patch per
control, and confirm the verifier rejects each for its named
reason. Exits 0 only when every control is rejected."""
import os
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
        ignore=shutil.ignore_patterns(".git", "__pycache__", "*.pyc"),
    )


def run(cmd, cwd):
    env = dict(os.environ)
    env.pop("REQUIRE_LIVE_INFRA", None)
    return subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, env=env)


def main():
    failures = 0
    with tempfile.TemporaryDirectory() as tmp:
        for name, expected in CONTROLS:
            work = pathlib.Path(tmp) / name
            stage(work)
            applied = run(["bash", "solution/solve.sh"], work)
            if applied.returncode != 0:
                print("CONTROL %s: reference apply failed" % name)
                failures += 1
                continue
            patch = ROOT / "eval_logs" / "negative" / ("%s.patch" % name)
            sabotage = run(["patch", "-p1", "--silent", "-i", str(patch)], work)
            if sabotage.returncode != 0:
                print("CONTROL %s: sabotage patch failed to apply" % name)
                failures += 1
                continue
            result = run(["ruby", "verifier/verify.rb"], work)
            named = any(
                line.startswith("FAIL") and expected in line
                for line in result.stdout.splitlines()
            )
            if result.returncode != 0 and named:
                print("CONTROL %s: rejected as expected "
                      "(verifier exit %d, named check failed)"
                      % (name, result.returncode))
            else:
                print("CONTROL %s: NOT rejected "
                      "(verifier exit %d, named=%s)"
                      % (name, result.returncode, named))
                failures += 1
    print("negative controls: %d/%d rejected"
          % (len(CONTROLS) - failures, len(CONTROLS)))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
