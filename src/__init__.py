"""Depot operations tooling for the stock reservation monolith.

The package sits beside the Ruby workspace. It probes the live
Postgres, Redis, and api services, syncs stock snapshots into the
cache, audits reservations against orders, warms cache entries after
a cold start, and aggregates one health report for operators.
"""
from .audit import ReservationAudit, audit_rows
from .config import OpsConfig, load_config
from .errors import OpsError, ProbeFailure
from .health import HealthAggregator
from .metrics import MetricsRegistry
from .pg_gateway import PostgresGateway
from .probe import LiveProbe, ProbeReport
from .redis_gateway import RedisGateway
from .snapshot import StockSnapshotSync
from .warmup import CacheWarmup

__version__ = "3.0.0"

__all__ = [
    "CacheWarmup",
    "HealthAggregator",
    "LiveProbe",
    "MetricsRegistry",
    "OpsConfig",
    "OpsError",
    "PostgresGateway",
    "ProbeFailure",
    "ProbeReport",
    "RedisGateway",
    "ReservationAudit",
    "StockSnapshotSync",
    "__version__",
    "audit_rows",
    "load_config",
]
