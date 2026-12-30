"""Behaviour tests for the depot operations package in src/.

Driver level fakes record close calls so connection cleanup is
asserted, and gateway level stubs feed snapshot, audit, warmup,
probe, and health with deterministic depot rows. Live service checks
run through the probe command in the compose verify service.
"""
import io
import json
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from src.audit import ReservationAudit, audit_rows
from src.cli import main as cli_main
from src.config import load_config, parse_database_url, parse_redis_url
from src.errors import DatabaseUnavailable, ProbeFailure, ValidationError
from src.formatting import format_cents, stock_key
from src.health import HealthAggregator, overall_status
from src.metrics import MetricsRegistry
from src.pg_gateway import PostgresGateway
from src.probe import LiveProbe
from src.redis_gateway import RedisGateway
from src.retry import RetryPolicy, run_with_retry
from src.snapshot import StockSnapshotSync, diff_positions
from src.validation import validate_part_row, validate_sku
from src.warmup import CacheWarmup, ttl_with_jitter

LIVE_ENV = {
    "DATABASE_URL": "postgres://depot:depot-local@db:5432/depot",
    "REDIS_URL": "redis://cache:6379/0",
    "API_BASE_URL": "http://api:8080",
    "REQUIRE_LIVE_INFRA": "1",
}

PARTS = [
    {"sku": "PUMP-40", "name": "Harbour pump", "zone": "North",
     "on_hand": 14, "supplier_ref": "SUP-1",
     "lots": [{"quantity": 14, "lot_ref": "L1"}]},
    {"sku": "HOSE-25", "name": "Deck hose", "zone": "South",
     "on_hand": 38, "supplier_ref": "SUP-2",
     "lots": [{"quantity": 38, "lot_ref": "L2"}]},
]
ORDERS = [
    {"id": 101, "customer_ref": "CUST-1", "status_code": 0,
     "status": "pending", "total_cents": 12000, "currency": "USD",
     "lines": [{"sku": "PUMP-40", "quantity": 1,
                "unit_price_cents": 12000}]},
    {"id": 106, "customer_ref": "CUST-2", "status_code": 1,
     "status": "reserved", "total_cents": 5000, "currency": "USD",
     "lines": [{"sku": "HOSE-25", "quantity": 2,
                "unit_price_cents": 2500}]},
]
RESERVATIONS = [
    {"id": 501, "order_id": 106, "status": "reserved",
     "allocations": [{"sku": "HOSE-25", "quantity": 2, "lot_ref": "L2"}],
     "idempotency_key": "live-abc123"},
]


class StubPg:
    def __init__(self):
        self.events = []

    def ping(self):
        return {"database": "ok", "host": "db", "database_name": "depot"}

    def table_counts(self):
        return {"depot_parts": 2, "depot_orders": 2,
                "depot_reservations": 1, "depot_audit": 0}

    def fetch_parts(self, limit=1000, offset=0):
        return [dict(part) for part in PARTS[offset:offset + limit]]

    def fetch_orders(self, limit=1000, offset=0):
        return [dict(order) for order in ORDERS[offset:offset + limit]]

    def fetch_reservations(self, limit=1000, offset=0):
        return [dict(row) for row in RESERVATIONS[offset:offset + limit]]

    def orders_by_status(self):
        return {"pending": 1, "reserved": 1}

    def record_audit_event(self, event_type, subject, details):
        self.events.append((event_type, subject, details))
        return True


class StubCache:
    def __init__(self):
        self.store = {}
        self.ttls = {}

    def ping(self):
        return {"cache": "ok", "host": "cache", "db_index": 0}

    def set_json(self, key, payload, ttl_seconds):
        self.store[key] = json.loads(json.dumps(payload))
        self.ttls[key] = ttl_seconds
        return True

    def get_json(self, key):
        return self.store.get(key)

    def delete(self, key):
        return 1 if self.store.pop(key, None) is not None else 0

    def ttl(self, key):
        return self.ttls.get(key, -2)

    def write_many_json(self, entries):
        for key, payload, ttl in entries:
            self.set_json(key, payload, ttl)
        return {"requested": len(entries), "written": len(entries),
                "failed_keys": []}

    def read_many_json(self, keys):
        return {key: self.store[key] for key in keys if key in self.store}

    def info_summary(self):
        return {"redis_version": "7.2.0"}

    def key_count(self, pattern=None):
        return len(self.store)


class FakeCursor:
    def __init__(self, rows, fail=False):
        self.rows = rows
        self.fail = fail
        self.description = [("value",)]
        self.closed = False
        self.executed = []

    def execute(self, sql, params=()):
        self.executed.append((sql, params))
        if self.fail:
            raise RuntimeError("driver boom")

    def fetchall(self):
        return self.rows

    def close(self):
        self.closed = True


class FakeConnection:
    def __init__(self, rows, fail=False):
        self.cursor_obj = FakeCursor(rows, fail=fail)
        self.closed = False
        self.committed = False
        self.rolled_back = False

    def cursor(self):
        return self.cursor_obj

    def commit(self):
        self.committed = True

    def rollback(self):
        self.rolled_back = True

    def close(self):
        self.closed = True


class FakeRedisClient:
    def __init__(self):
        self.store = {}
        self.closed = False

    def ping(self):
        return True

    def set(self, key, value, ex=None):
        self.store[key] = value
        return True

    def get(self, key):
        return self.store.get(key)

    def delete(self, key):
        return 1 if self.store.pop(key, None) is not None else 0

    def ttl(self, key):
        return 30 if key in self.store else -2

    def close(self):
        self.closed = True


class ConfigAndValidationTest(unittest.TestCase):
    def test_live_env_parses_service_urls(self):
        config = load_config(LIVE_ENV)
        self.assertTrue(config.live_configured)
        self.assertTrue(config.require_live_infra)
        self.assertEqual("db", config.database.host)
        self.assertEqual("cache", config.cache.host)
        self.assertNotIn("depot-local", json.dumps(config.summary()))

    def test_url_parsers_reject_wrong_schemes(self):
        with self.assertRaises(Exception):
            parse_database_url("mysql://depot@db/depot")
        with self.assertRaises(Exception):
            parse_redis_url("http://cache:6379/0")

    def test_sku_and_part_validation(self):
        self.assertEqual("PUMP-40", validate_sku("PUMP-40"))
        self.assertEqual("SEAL-KIT", validate_sku("SEAL-KIT"))
        with self.assertRaises(ValidationError):
            validate_sku("pump 40")
        with self.assertRaises(ValidationError):
            validate_part_row({"sku": "PUMP-40", "name": "x",
                               "on_hand": -1})

    def test_formatting_and_keys(self):
        self.assertEqual("USD 1,234.56", format_cents(123456))
        self.assertEqual("depot:stock:PUMP-40", stock_key("depot", "PUMP-40"))


class RetryAndMetricsTest(unittest.TestCase):
    def test_retry_recovers_and_counts_attempts(self):
        calls = {"count": 0}

        def flaky():
            calls["count"] += 1
            if calls["count"] < 3:
                raise ConnectionError("not ready")
            return "ready"

        outcome = run_with_retry(
            "flaky", flaky,
            policy=RetryPolicy(attempts=3, base_delay=0.01),
            sleep=lambda delay: None,
        )
        self.assertEqual("ready", outcome.value)
        self.assertEqual(3, outcome.attempts_used)

    def test_metrics_snapshot_and_timer(self):
        metrics = MetricsRegistry()
        metrics.increment("rows", amount=5)
        metrics.set_gauge("pg_up", 1)
        with metrics.timer("query"):
            pass
        snap = metrics.snapshot()
        self.assertEqual(5, snap["counters"]["rows"])
        self.assertEqual(1, snap["timers"]["query"]["count"])


class GatewayCleanupTest(unittest.TestCase):
    def test_postgres_gateway_closes_connection_and_cursor(self):
        config = load_config(LIVE_ENV)
        connection = FakeConnection([(1,)])
        gateway = PostgresGateway(
            config, connect=lambda settings: connection
        )
        self.assertEqual("ok", gateway.ping()["database"])
        self.assertTrue(connection.closed)
        self.assertTrue(connection.cursor_obj.closed)

    def test_postgres_gateway_closes_on_driver_failure(self):
        config = load_config(dict(LIVE_ENV, OPS_RETRY_ATTEMPTS="1"))
        connection = FakeConnection([], fail=True)
        gateway = PostgresGateway(
            config, connect=lambda settings: connection
        )
        with self.assertRaises(DatabaseUnavailable):
            gateway.ping()
        self.assertTrue(connection.closed)
        self.assertTrue(connection.cursor_obj.closed)
        self.assertTrue(connection.rolled_back)

    def test_redis_gateway_closes_client(self):
        config = load_config(LIVE_ENV)
        client = FakeRedisClient()
        gateway = RedisGateway(
            config, client_factory=lambda settings: client
        )
        key, payload = gateway.write_stock_position(PARTS[0])
        self.assertEqual("depot:stock:PUMP-40", key)
        self.assertEqual(14, payload["on_hand"])
        self.assertTrue(client.closed)


class OperationsFlowTest(unittest.TestCase):
    def setUp(self):
        self.config = load_config(LIVE_ENV)
        self.pg = StubPg()
        self.cache = StubCache()

    def test_snapshot_sync_writes_and_verifies(self):
        sync = StockSnapshotSync(
            self.config, pg_gateway=self.pg, redis_gateway=self.cache
        )
        report = sync.sync(record_event=True)
        self.assertEqual(2, report["parts_synced"])
        self.assertEqual(52, report["total_on_hand"])
        cached = self.cache.get_json("depot:stock:PUMP-40")
        self.assertEqual(14, cached["on_hand"])
        self.assertEqual(1, len(self.pg.events))

    def test_snapshot_diff_reports_missing_and_mismatch(self):
        diff = diff_positions(PARTS, {"PUMP-40": {"on_hand": 9}})
        self.assertEqual(["HOSE-25"], diff["missing"])
        self.assertEqual(1, len(diff["mismatched"]))

    def test_audit_clean_rows_pass_and_dirty_rows_fail(self):
        clean = audit_rows(PARTS, ORDERS, RESERVATIONS)
        self.assertEqual([], [f for f in clean if f["severity"] == "error"])
        dirty = [dict(RESERVATIONS[0], id=502), dict(RESERVATIONS[0])]
        findings = audit_rows(PARTS, ORDERS, dirty)
        codes = {finding["code"] for finding in findings}
        self.assertIn("duplicate_idempotency_key", codes)

    def test_audit_command_report(self):
        audit = ReservationAudit(self.config, pg_gateway=self.pg)
        report = audit.run()
        self.assertTrue(report["ok"])
        self.assertEqual(2, report["orders_checked"])

    def test_warmup_writes_stock_orders_and_catalog(self):
        warmup = CacheWarmup(
            self.config, pg_gateway=self.pg, redis_gateway=self.cache
        )
        report = warmup.run(sample_size=4)
        self.assertEqual(2, report["stock_entries"])
        self.assertEqual(2, report["order_entries"])
        self.assertGreaterEqual(report["catalog_entries"], 2)
        self.assertEqual("100.0%", report["hit_rate"])
        self.assertGreater(ttl_with_jitter(300, "depot:stock:PUMP-40"), 200)

    def test_probe_passes_with_stub_gateways(self):
        class FakeResponse:
            status = 200

            def read(self):
                return json.dumps({
                    "status": "ok",
                    "database": {"database": "ok"},
                    "cache": {"cache": "ok"},
                }).encode("utf-8")

            def __enter__(self):
                return self

            def __exit__(self, *args):
                return False

        probe = LiveProbe(
            self.config, pg_gateway=self.pg, redis_gateway=self.cache,
            opener=lambda request, timeout=None: FakeResponse(),
        )
        report = probe.run(raise_on_failure=True)
        self.assertTrue(report.ok)
        self.assertEqual(["postgres", "redis", "api"], report.passed)

    def test_probe_skips_offline_and_fails_live_without_urls(self):
        offline = load_config({})
        report = LiveProbe(offline).run()
        self.assertTrue(report.ok)
        self.assertEqual(3, len(report.skipped))
        live_missing = load_config({"REQUIRE_LIVE_INFRA": "1"})
        with self.assertRaises(ProbeFailure):
            LiveProbe(live_missing).run(raise_on_failure=True)

    def test_health_aggregation_status(self):
        self.assertEqual("ok", overall_status(
            {"a": {"status": "ok"}, "b": {"status": "ok"}}))
        self.assertEqual("degraded", overall_status(
            {"a": {"status": "ok"}, "b": {"status": "error"}}))
        aggregator = HealthAggregator(
            self.config, pg_gateway=self.pg, redis_gateway=self.cache,
            probe=LiveProbe(self.config, pg_gateway=self.pg,
                            redis_gateway=self.cache,
                            opener=lambda req, timeout=None: (_ for _ in ()).throw(OSError("down"))),
        )
        report = aggregator.run()
        self.assertIn(report["status"], ("ok", "degraded"))
        self.assertEqual("ok", report["components"]["database"]["status"])


class CliTest(unittest.TestCase):
    def test_cli_config_json(self):
        out = io.StringIO()
        status = cli_main(["config", "--json"], env=LIVE_ENV, stdout=out)
        self.assertEqual(0, status)
        payload = json.loads(out.getvalue())
        self.assertEqual("db", payload["database"]["host"])

    def test_cli_probe_offline_skips(self):
        out = io.StringIO()
        status = cli_main(["probe", "--json"], env={}, stdout=out)
        self.assertEqual(0, status)
        payload = json.loads(out.getvalue())
        self.assertEqual(3, len(payload["skipped"]))


if __name__ == "__main__":
    unittest.main()
