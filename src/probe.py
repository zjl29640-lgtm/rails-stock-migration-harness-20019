"""Live probe across Postgres, Redis, and the HTTP api service.

The compose verify service runs this after the Ruby suite with
REQUIRE_LIVE_INFRA=1, so any failed check is a hard failure there.
Offline, the same code reports skipped checks instead of pretending
the services answered, which keeps local evidence honest.
"""
import json
import secrets
import urllib.error
import urllib.request
from dataclasses import dataclass, field

from .errors import ApiUnavailable, ProbeFailure, is_unavailable
from .formatting import format_duration, format_timestamp, probe_key
from .metrics import MetricsRegistry
from .pg_gateway import PostgresGateway
from .redis_gateway import RedisGateway


@dataclass
class CheckResult:
    name: str
    status: str
    detail: dict = field(default_factory=dict)
    error: str = ""

    def to_dict(self):
        payload = {"name": self.name, "status": self.status,
                   "detail": self.detail}
        if self.error:
            payload["error"] = self.error
        return payload


@dataclass
class ProbeReport:
    checks: list
    require_live: bool
    generated_at: str = field(default_factory=format_timestamp)

    @property
    def failed(self):
        return [check.name for check in self.checks if check.status == "fail"]

    @property
    def passed(self):
        return [check.name for check in self.checks if check.status == "pass"]

    @property
    def skipped(self):
        return [check.name for check in self.checks
                if check.status == "skipped"]

    @property
    def ok(self):
        if self.failed:
            return False
        if self.require_live and self.skipped:
            return False
        return True

    def to_dict(self):
        return {
            "generated_at": self.generated_at,
            "require_live_infra": self.require_live,
            "ok": self.ok,
            "passed": self.passed,
            "failed": self.failed,
            "skipped": self.skipped,
            "checks": [check.to_dict() for check in self.checks],
        }

    def render_text(self):
        lines = []
        for check in self.checks:
            lines.append("%s %s" % (check.status.upper(), check.name))
            if check.error:
                lines.append("  %s" % check.error)
        lines.append(
            "probe: %d passed, %d failed, %d skipped"
            % (len(self.passed), len(self.failed), len(self.skipped))
        )
        return "\n".join(lines)


class LiveProbe:
    def __init__(self, config, metrics=None, pg_gateway=None,
                 redis_gateway=None, opener=None):
        self.config = config
        self.metrics = metrics or MetricsRegistry()
        self.pg = pg_gateway or PostgresGateway(config, metrics=self.metrics)
        self.cache = redis_gateway or RedisGateway(config, metrics=self.metrics)
        self._opener = opener or urllib.request.urlopen

    def _guarded(self, name, configured, fn):
        if not configured:
            return CheckResult(name, "skipped",
                               {"reason": "service url not configured"})
        try:
            with self.metrics.timer("probe_check_seconds",
                                    labels={"check": name}):
                detail = fn()
            return CheckResult(name, "pass", detail or {})
        except Exception as error:
            self.metrics.increment("probe_failures", labels={"check": name})
            return CheckResult(name, "fail", {}, error=str(error))

    def check_postgres(self):
        def run():
            health = self.pg.ping()
            counts = self.pg.table_counts()
            if counts.get("depot_parts", 0) < 1:
                raise ProbeFailure(["postgres_rows"],
                                   {"counts": counts})
            return {"health": health, "table_counts": counts}

        return self._guarded(
            "postgres", self.config.database.configured, run
        )

    def check_redis_roundtrip(self):
        def run():
            health = self.cache.ping()
            token = secrets.token_hex(6)
            key = probe_key(self.config.cache_prefix, token)
            payload = {"probe": token, "value": 42,
                       "at": format_timestamp()}
            try:
                self.cache.set_json(
                    key, payload, self.config.probe_ttl_seconds
                )
                read_back = self.cache.get_json(key)
                ttl = self.cache.ttl(key)
            finally:
                self.cache.delete(key)
            if read_back != payload:
                raise ProbeFailure(["redis_roundtrip"],
                                   {"expected": payload, "got": read_back})
            if ttl <= 0 or ttl > self.config.probe_ttl_seconds:
                raise ProbeFailure(["redis_ttl"], {"ttl": ttl})
            return {"health": health, "key": key, "ttl_seconds": ttl}

        return self._guarded("redis", self.config.cache.configured, run)

    def check_api_health(self):
        def run():
            url = self.config.api_base_url + "/health"
            request = urllib.request.Request(
                url, headers={"Accept": "application/json"}
            )
            try:
                with self._opener(
                    request, timeout=self.config.database.timeout_seconds
                ) as response:
                    body = response.read().decode("utf-8")
                    status = int(response.status)
            except (urllib.error.URLError, OSError) as error:
                raise ApiUnavailable(
                    "api health call failed: %s" % error, {"url": url}
                )
            if status != 200:
                raise ApiUnavailable(
                    "api health returned %d" % status, {"url": url}
                )
            parsed = json.loads(body)
            if parsed.get("status") != "ok":
                raise ProbeFailure(["api_health"], {"body": parsed})
            return {"url": url, "status": parsed.get("status"),
                    "database": parsed.get("database"),
                    "cache": parsed.get("cache")}

        return self._guarded("api", bool(self.config.api_base_url), run)

    def run(self, raise_on_failure=False):
        checks = [
            self.check_postgres(),
            self.check_redis_roundtrip(),
            self.check_api_health(),
        ]
        report = ProbeReport(
            checks=checks, require_live=self.config.require_live_infra
        )
        self.metrics.set_gauge("probe_ok", 1 if report.ok else 0)
        if raise_on_failure and not report.ok:
            failed = report.failed or report.skipped
            raise ProbeFailure(failed, report.to_dict())
        return report


def probe_or_raise(config, metrics=None):
    """Run the probe and raise ProbeFailure when live checks fail."""
    probe = LiveProbe(config, metrics=metrics)
    started = probe.metrics.snapshot()["elapsed_seconds"]
    report = probe.run(raise_on_failure=config.require_live_infra)
    elapsed = probe.metrics.snapshot()["elapsed_seconds"] - started
    payload = report.to_dict()
    payload["elapsed"] = format_duration(elapsed)
    payload["metrics"] = probe.metrics.snapshot()
    return payload


def failure_is_unavailable(error):
    return is_unavailable(error)
