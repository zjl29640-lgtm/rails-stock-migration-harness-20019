"""Health aggregation across database, cache, api, and freshness.

One report answers the questions an operator asks first: are the
services answering, how many depot rows are mirrored, how fresh is
the cached stock snapshot, and does the reservation audit agree with
the tables. Overall status is ok, degraded, or down, never a guess.
"""
from .audit import ReservationAudit
from .formatting import format_timestamp, render_table, stock_key
from .metrics import MetricsRegistry
from .pg_gateway import PostgresGateway
from .probe import LiveProbe
from .redis_gateway import RedisGateway


def overall_status(components):
    states = [component.get("status") for component in components.values()]
    if states and all(state == "ok" for state in states):
        return "ok"
    if any(state == "ok" for state in states):
        return "degraded"
    return "down"


def exit_code_for_status(status):
    return {"ok": 0, "degraded": 4, "down": 3}.get(status, 1)


class HealthAggregator:
    def __init__(self, config, metrics=None, pg_gateway=None,
                 redis_gateway=None, probe=None, audit=None):
        self.config = config
        self.metrics = metrics or MetricsRegistry()
        self.pg = pg_gateway or PostgresGateway(config, metrics=self.metrics)
        self.cache = redis_gateway or RedisGateway(config, metrics=self.metrics)
        self.probe = probe or LiveProbe(
            config, metrics=self.metrics,
            pg_gateway=self.pg, redis_gateway=self.cache,
        )
        self.audit = audit or ReservationAudit(
            config, metrics=self.metrics, pg_gateway=self.pg
        )

    def _component(self, name, configured, fn):
        if not configured:
            return {"status": "skipped",
                    "reason": "service url not configured"}
        try:
            detail = fn()
            return {"status": "ok", "detail": detail}
        except Exception as error:
            self.metrics.increment("health_failures", labels={"part": name})
            return {"status": "error", "error": str(error)}

    def database_component(self):
        def run():
            health = self.pg.ping()
            return {"health": health, "table_counts": self.pg.table_counts(),
                    "orders_by_status": self.pg.orders_by_status()}

        return self._component(
            "database", self.config.database.configured, run
        )

    def cache_component(self):
        def run():
            health = self.cache.ping()
            return {
                "health": health,
                "info": self.cache.info_summary(),
                "depot_keys": self.cache.key_count(),
            }

        return self._component("cache", self.config.cache.configured, run)

    def freshness_component(self):
        def run():
            parts = self.pg.fetch_parts(limit=10000)
            if not parts:
                return {"parts": 0, "cached": 0, "min_ttl_seconds": None}
            keys = [
                stock_key(self.config.cache_prefix, part["sku"])
                for part in parts
            ]
            cached = self.cache.read_many_json(keys)
            ttls = [
                self.cache.ttl(key) for key in keys if key in cached
            ]
            live_ttls = [value for value in ttls if value > 0]
            return {
                "parts": len(parts),
                "cached": len(cached),
                "missing": len(parts) - len(cached),
                "min_ttl_seconds": min(live_ttls) if live_ttls else None,
                "max_ttl_seconds": max(live_ttls) if live_ttls else None,
            }

        configured = self.config.live_configured
        component = self._component("freshness", configured, run)
        if component["status"] == "ok" and component["detail"]["missing"]:
            component["status"] = "degraded"
        return component

    def audit_component(self):
        def run():
            report = self.audit.run()
            return {"ok": report["ok"], "summary": report["summary"],
                    "orders_checked": report["orders_checked"],
                    "reservations_checked": report["reservations_checked"]}

        component = self._component(
            "audit", self.config.database.configured, run
        )
        if component["status"] == "ok" and not component["detail"]["ok"]:
            component["status"] = "degraded"
        return component

    def run(self, include_audit=True):
        probe_report = self.probe.run()
        components = {
            "database": self.database_component(),
            "cache": self.cache_component(),
            "freshness": self.freshness_component(),
        }
        if include_audit:
            components["audit"] = self.audit_component()
        api_check = [
            check for check in probe_report.checks if check.name == "api"
        ]
        if api_check:
            check = api_check[0]
            mapped = {"pass": "ok", "fail": "error",
                      "skipped": "skipped"}[check.status]
            components["api"] = {"status": mapped, "detail": check.detail}
            if check.error:
                components["api"]["error"] = check.error
        status = overall_status(components)
        if self.config.require_live_infra and status != "ok":
            status = "degraded" if status == "ok" else status
        report = {
            "generated_at": format_timestamp(),
            "status": status,
            "require_live_infra": self.config.require_live_infra,
            "config": self.config.summary(),
            "components": components,
            "probe": probe_report.to_dict(),
            "metrics": self.metrics.snapshot(),
        }
        self.metrics.set_gauge("health_ok", 1 if status == "ok" else 0)
        return report

    def render_text(self, report):
        rows = []
        for name in sorted(report["components"]):
            component = report["components"][name]
            rows.append([name, component["status"],
                         component.get("error", "")])
        table = render_table(["component", "status", "error"], rows)
        return "health: %s\n%s" % (report["status"], table)
