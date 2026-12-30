#!/usr/bin/env python3
"""Replay every milestone checkpoint in DAG order.

Evidence goes to --out-dir when given; without it the replay is
read only apart from temporary files inside each checkpoint.
"""
import argparse
import json
import os
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("--out-dir", default=None)
    args = parser.parse_args(argv)
    dag = json.loads((ROOT / "milestones/DAG.json").read_text(encoding="utf-8"))
    seen = set()
    results = []
    failures = 0
    env = dict(os.environ)
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    env.pop("REQUIRE_LIVE_INFRA", None)
    for milestone in dag["milestones"]:
        missing = [dep for dep in milestone["depends_on"] if dep not in seen]
        if missing:
            print("%s: missing dependencies %s" % (milestone["id"], missing))
            failures += 1
            continue
        checkpoint_dir = milestone.get("checkpoint_dir") or milestone["checkpoint"]
        if not (ROOT / checkpoint_dir).is_dir():
            print("%s: checkpoint directory missing" % milestone["id"])
            failures += 1
            continue
        result = subprocess.run(
            ["sh", milestone["verify"]], cwd=ROOT,
            capture_output=True, text=True, env=env)
        passed = result.returncode == 0
        results.append({"id": milestone["id"], "passed": passed,
                        "exit_code": result.returncode})
        print("%s checkpoint %s: %s"
              % (milestone["id"], checkpoint_dir,
                 "PASS" if passed else "FAIL"))
        if not passed:
            failures += 1
            print(result.stdout[-2000:])
            print(result.stderr[-2000:])
        seen.add(milestone["id"])
    report = {"milestones": results, "failures": failures}
    if args.out_dir:
        out_dir = pathlib.Path(args.out_dir)
        out_dir.mkdir(parents=True, exist_ok=True)
        (out_dir / "milestones_report.json").write_text(
            json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print("milestone replay: %d/%d passed"
          % (len(results) - failures, len(dag["milestones"])))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
