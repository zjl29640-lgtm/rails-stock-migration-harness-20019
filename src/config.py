"""Environment configuration for the depot operations tooling.

Compose passes DATABASE_URL, REDIS_URL, API_BASE_URL, and
REQUIRE_LIVE_INFRA into the verify and solve services. This module is
the single place that parses those values, so the probe, snapshot,
audit, and warmup commands all agree on hosts, ports, and timeouts.
"""
import os
from dataclasses import dataclass, field
from urllib.parse import unquote, urlparse

from .errors import ConfigError
from .validation import validate_key_prefix, validate_port, validate_ttl

TRUE_VALUES = frozenset(["1", "true", "yes", "on"])
FALSE_VALUES = frozenset(["0", "false", "no", "off", ""])


def parse_bool(name, raw, default=False):
    if raw is None:
        return default
    lowered = str(raw).strip().lower()
    if lowered in TRUE_VALUES:
        return True
    if lowered in FALSE_VALUES:
        return False
    raise ConfigError("%s must be a boolean value" % name, {"value": raw})


def parse_positive_float(name, raw, default, ceiling=120.0):
    if raw is None or str(raw).strip() == "":
        return float(default)
    try:
        number = float(raw)
    except (TypeError, ValueError):
        raise ConfigError("%s must be a number" % name, {"value": raw})
    if number <= 0 or number > ceiling:
        raise ConfigError(
            "%s must be between 0 and %s" % (name, ceiling), {"value": raw}
        )
    return number


def parse_positive_int(name, raw, default, ceiling=100000):
    if raw is None or str(raw).strip() == "":
        return int(default)
    try:
        number = int(str(raw).strip())
    except (TypeError, ValueError):
        raise ConfigError("%s must be an integer" % name, {"value": raw})
    if number < 1 or number > ceiling:
        raise ConfigError(
            "%s must be between 1 and %d" % (name, ceiling), {"value": raw}
        )
    return number


@dataclass(frozen=True)
class DatabaseSettings:
    host: str = "db"
    port: int = 5432
    database: str = "depot"
    user: str = "depot"
    password: str = field(default="", repr=False)
    timeout_seconds: float = 5.0
    configured: bool = False

    def summary(self):
        return {
            "host": self.host,
            "port": self.port,
            "database": self.database,
            "user": self.user,
            "configured": self.configured,
        }


@dataclass(frozen=True)
class CacheSettings:
    host: str = "cache"
    port: int = 6379
    db_index: int = 0
    password: str = field(default="", repr=False)
    timeout_seconds: float = 5.0
    configured: bool = False

    def summary(self):
        return {
            "host": self.host,
            "port": self.port,
            "db_index": self.db_index,
            "configured": self.configured,
        }


def parse_database_url(raw, timeout_seconds=5.0):
    if not raw:
        return DatabaseSettings(timeout_seconds=timeout_seconds)
    parsed = urlparse(raw)
    if parsed.scheme not in ("postgres", "postgresql"):
        raise ConfigError("DATABASE_URL scheme must be postgres", {})
    if not parsed.hostname:
        raise ConfigError("DATABASE_URL must name a host", {})
    database = parsed.path.lstrip("/") or "depot"
    return DatabaseSettings(
        host=parsed.hostname,
        port=validate_port(parsed.port or 5432, field="database port"),
        database=database,
        user=unquote(parsed.username or "depot"),
        password=unquote(parsed.password or ""),
        timeout_seconds=timeout_seconds,
        configured=True,
    )


def parse_redis_url(raw, timeout_seconds=5.0):
    if not raw:
        return CacheSettings(timeout_seconds=timeout_seconds)
    parsed = urlparse(raw)
    if parsed.scheme not in ("redis", "rediss"):
        raise ConfigError("REDIS_URL scheme must be redis", {})
    if not parsed.hostname:
        raise ConfigError("REDIS_URL must name a host", {})
    tail = parsed.path.lstrip("/")
    db_index = 0
    if tail:
        try:
            db_index = int(tail)
        except ValueError:
            raise ConfigError("REDIS_URL path must be a database index", {})
        if db_index < 0 or db_index > 15:
            raise ConfigError("REDIS_URL database index out of range", {})
    return CacheSettings(
        host=parsed.hostname,
        port=validate_port(parsed.port or 6379, field="cache port"),
        db_index=db_index,
        password=unquote(parsed.password or ""),
        timeout_seconds=timeout_seconds,
        configured=True,
    )


@dataclass(frozen=True)
class OpsConfig:
    database: DatabaseSettings = DatabaseSettings()
    cache: CacheSettings = CacheSettings()
    api_base_url: str = ""
    require_live_infra: bool = False
    cache_prefix: str = "depot"
    stock_ttl_seconds: int = 300
    order_ttl_seconds: int = 180
    probe_ttl_seconds: int = 30
    batch_size: int = 100
    retry_attempts: int = 3
    retry_base_delay: float = 0.2

    @property
    def live_configured(self):
        return self.database.configured and self.cache.configured

    def require_live(self, purpose):
        if self.require_live_infra and not self.live_configured:
            raise ConfigError(
                "%s needs DATABASE_URL and REDIS_URL in live mode" % purpose,
                {
                    "database_configured": self.database.configured,
                    "cache_configured": self.cache.configured,
                },
            )
        return self.live_configured

    def summary(self):
        return {
            "database": self.database.summary(),
            "cache": self.cache.summary(),
            "api_base_url": self.api_base_url,
            "require_live_infra": self.require_live_infra,
            "cache_prefix": self.cache_prefix,
            "stock_ttl_seconds": self.stock_ttl_seconds,
            "order_ttl_seconds": self.order_ttl_seconds,
            "batch_size": self.batch_size,
            "retry_attempts": self.retry_attempts,
        }


def load_config(env=None):
    source = os.environ if env is None else env
    connect_timeout = parse_positive_float(
        "OPS_CONNECT_TIMEOUT", source.get("OPS_CONNECT_TIMEOUT"), 5.0
    )
    api_base = (source.get("API_BASE_URL") or "").strip().rstrip("/")
    if api_base:
        parsed = urlparse(api_base)
        if parsed.scheme not in ("http", "https") or not parsed.hostname:
            raise ConfigError("API_BASE_URL must be an http url", {})
    return OpsConfig(
        database=parse_database_url(
            source.get("DATABASE_URL"), timeout_seconds=connect_timeout
        ),
        cache=parse_redis_url(
            source.get("REDIS_URL"), timeout_seconds=connect_timeout
        ),
        api_base_url=api_base,
        require_live_infra=parse_bool(
            "REQUIRE_LIVE_INFRA", source.get("REQUIRE_LIVE_INFRA")
        ),
        cache_prefix=validate_key_prefix(
            source.get("OPS_CACHE_PREFIX") or "depot"
        ),
        stock_ttl_seconds=validate_ttl(
            parse_positive_int(
                "OPS_STOCK_TTL", source.get("OPS_STOCK_TTL"), 300, ceiling=86400
            ),
            field="stock_ttl_seconds",
        ),
        order_ttl_seconds=validate_ttl(
            parse_positive_int(
                "OPS_ORDER_TTL", source.get("OPS_ORDER_TTL"), 180, ceiling=86400
            ),
            field="order_ttl_seconds",
        ),
        probe_ttl_seconds=validate_ttl(
            parse_positive_int(
                "OPS_PROBE_TTL", source.get("OPS_PROBE_TTL"), 30, ceiling=3600
            ),
            field="probe_ttl_seconds",
        ),
        batch_size=parse_positive_int(
            "OPS_BATCH_SIZE", source.get("OPS_BATCH_SIZE"), 100, ceiling=5000
        ),
        retry_attempts=parse_positive_int(
            "OPS_RETRY_ATTEMPTS", source.get("OPS_RETRY_ATTEMPTS"), 3, ceiling=10
        ),
        retry_base_delay=parse_positive_float(
            "OPS_RETRY_BASE_DELAY", source.get("OPS_RETRY_BASE_DELAY"), 0.2,
            ceiling=10.0,
        ),
    )
