"""Command line entrypoint for depot operations tooling.

Commands: probe, snapshot, audit, warmup, health, and config. The
compose verify service runs the probe with REQUIRE_LIVE_INFRA=1 after
the Ruby suite, so a dead db, cache, or api service fails the whole
verification instead of passing on offline checks alone.
"""
import argparse
import json
import sys

from .audit import ReservationAudit
from .config import load_config
from .errors import describe, exit_status_for
from .formatting import pretty_json, render_table
from .health import HealthAggregator, exit_code_for_status
from .metrics import MetricsRegistry
from .probe import LiveProbe
from .snapshot import StockSnapshotSync
from .warmup import CacheWarmup

COMMANDS = ("probe", "snapshot", "audit", "warmup", "health", "config")


def build_parser():
    parser = argparse.ArgumentParser(
        prog="depot-ops",
        description="Depot operations checks against Postgres and Redis.",
    )
    parser.add_argument("command", choices=COMMANDS)
    parser.add_argument("--json", action="store_true",
                        help="print the report as JSON")
    parser.add_argument("--record-event", action="store_true",
                        help="append an operations event to depot_audit")
    parser.add_argument("--verify-only", action="store_true",
                        help="snapshot command reads cache without writing")
    parser.add_argument("--sample-size", type=int, default=25,
                        help="warmup readback sample size")
    parser.add_argument("--no-audit", action="store_true",
                        help="health command skips the reservation audit")
    return parser


def run_command(command, config, metrics, args):
    if command == "config":
        return config.summary(), 0
    if command == "probe":
        probe = LiveProbe(config, metrics=metrics)
        report = probe.run(
            raise_on_failure=config.require_live_infra
        )
        payload = report.to_dict()
        payload["metrics"] = metrics.snapshot()
        return payload, 0 if report.ok else 4
    if command == "snapshot":
        sync = StockSnapshotSync(config, metrics=metrics)
        if args.verify_only:
            payload = sync.verify_only()
            return payload, 0 if payload["ok"] else 5
        payload = sync.sync(record_event=args.record_event)
        payload["metrics"] = metrics.snapshot()
        return payload, 0
    if command == "audit":
        audit = ReservationAudit(config, metrics=metrics)
        payload = audit.run(record_event=args.record_event)
        payload["metrics"] = metrics.snapshot()
        return payload, 0 if payload["ok"] else 6
    if command == "warmup":
        warmup = CacheWarmup(config, metrics=metrics)
        payload = warmup.run(
            sample_size=max(1, args.sample_size),
            record_event=args.record_event,
        )
        payload["metrics"] = metrics.snapshot()
        return payload, 0
    if command == "health":
        aggregator = HealthAggregator(config, metrics=metrics)
        payload = aggregator.run(include_audit=not args.no_audit)
        if config.require_live_infra and payload["status"] != "ok":
            return payload, exit_code_for_status(payload["status"])
        return payload, exit_code_for_status(payload["status"])
    raise ValueError("unknown command %s" % command)


def render_text(command, payload):
    if command == "config":
        rows = [
            ["database", "%s:%d/%s" % (
                payload["database"]["host"], payload["database"]["port"],
                payload["database"]["database"])],
            ["cache", "%s:%d/%d" % (
                payload["cache"]["host"], payload["cache"]["port"],
                payload["cache"]["db_index"])],
            ["api_base_url", payload["api_base_url"] or "not set"],
            ["require_live_infra", payload["require_live_infra"]],
            ["cache_prefix", payload["cache_prefix"]],
        ]
        return render_table(["setting", "value"], rows)
    if command == "probe":
        lines = []
        for check in payload["checks"]:
            lines.append("%s %s" % (check["status"].upper(), check["name"]))
        lines.append("probe ok: %s" % payload["ok"])
        return "\n".join(lines)
    if command == "health":
        lines = ["health: %s" % payload["status"]]
        for name in sorted(payload["components"]):
            lines.append(
                "%s %s" % (name, payload["components"][name]["status"])
            )
        return "\n".join(lines)
    return pretty_json(
        {key: value for key, value in payload.items() if key != "metrics"}
    )


def main(argv=None, env=None, stdout=None, stderr=None):
    out = stdout if stdout is not None else sys.stdout
    err = stderr if stderr is not None else sys.stderr
    args = build_parser().parse_args(argv)
    metrics = MetricsRegistry()
    try:
        config = load_config(env)
        payload, status = run_command(args.command, config, metrics, args)
    except Exception as error:
        detail = describe(error)
        if args.json:
            out.write(json.dumps(detail, indent=2, sort_keys=True) + "\n")
        else:
            err.write("depot-ops %s failed: %s\n"
                      % (args.command, detail["message"]))
        return exit_status_for(error)
    if args.json:
        out.write(pretty_json(payload) + "\n")
    else:
        out.write(render_text(args.command, payload) + "\n")
    return status


if __name__ == "__main__":
    raise SystemExit(main())
