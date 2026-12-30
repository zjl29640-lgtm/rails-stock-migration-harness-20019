"""Redis access for depot operations through redis.Redis.

Stock positions and order summaries are cached as stable JSON under a
configurable prefix, matching the keys the Ruby cache layer writes.
Every client is closed in a finally block, and pipelined warmup writes
report per key results instead of assuming the batch landed.
"""
import json

import redis

from .errors import CacheUnavailable
from .formatting import order_key, stable_json, stock_key
from .metrics import MetricsRegistry
from .retry import RetryPolicy, run_with_retry
from .validation import validate_sku, validate_ttl


class RedisGateway:
    """Short lived clients, one per operation, always closed."""

    def __init__(self, config, metrics=None, client_factory=None):
        self.config = config
        self.settings = config.cache
        self.metrics = metrics or MetricsRegistry()
        self._factory_override = client_factory
        self.retry_policy = RetryPolicy.from_config(config)

    def _open(self):
        if self._factory_override is not None:
            return self._factory_override(self.settings)
        return redis.Redis(
            host=self.settings.host,
            port=self.settings.port,
            db=self.settings.db_index,
            password=self.settings.password or None,
            decode_responses=True,
            socket_timeout=self.settings.timeout_seconds,
            socket_connect_timeout=self.settings.timeout_seconds,
        )

    def _call(self, operation, fn):
        def attempt():
            client = self._open()
            try:
                with self.metrics.timer("redis_call_seconds",
                                        labels={"op": operation}):
                    return fn(client)
            except CacheUnavailable:
                raise
            except Exception as error:
                raise CacheUnavailable(
                    "redis %s failed for %s:%d: %s"
                    % (operation, self.settings.host,
                       self.settings.port, error),
                    {"operation": operation, "host": self.settings.host},
                )
            finally:
                try:
                    client.close()
                except Exception:
                    pass

        outcome = run_with_retry(
            "redis %s" % operation, attempt, policy=self.retry_policy
        )
        self.metrics.increment("redis_calls", labels={"op": operation})
        return outcome.value

    def ping(self):
        answer = self._call("ping", lambda client: client.ping())
        ok = answer is True or str(answer).upper() == "PONG"
        self.metrics.set_gauge("redis_up", 1 if ok else 0)
        return {"cache": "ok" if ok else "error",
                "host": self.settings.host, "db_index": self.settings.db_index}

    def set_json(self, key, payload, ttl_seconds):
        ttl = validate_ttl(ttl_seconds)
        body = stable_json(payload)
        result = self._call(
            "set_json", lambda client: client.set(key, body, ex=ttl)
        )
        self.metrics.increment("redis_keys_written")
        return bool(result)

    def get_json(self, key):
        raw = self._call("get_json", lambda client: client.get(key))
        if raw is None:
            self.metrics.increment("redis_cache_misses")
            return None
        self.metrics.increment("redis_cache_hits")
        try:
            return json.loads(raw)
        except ValueError as error:
            raise CacheUnavailable(
                "redis value at %s is not json: %s" % (key, error),
                {"key": key},
            )

    def delete(self, key):
        removed = self._call("delete", lambda client: client.delete(key))
        return int(removed or 0)

    def ttl(self, key):
        return int(self._call("ttl", lambda client: client.ttl(key)))

    def exists(self, key):
        return bool(self._call("exists", lambda client: client.exists(key)))

    def write_stock_position(self, part, ttl_seconds=None):
        payload = {
            "sku": validate_sku(part["sku"]),
            "name": part.get("name"),
            "zone": part.get("zone"),
            "on_hand": int(part["on_hand"]),
            "supplier_ref": part.get("supplier_ref"),
            "lots": part.get("lots") or [],
        }
        key = stock_key(self.config.cache_prefix, payload["sku"])
        ttl = ttl_seconds or self.config.stock_ttl_seconds
        self.set_json(key, payload, ttl)
        return key, payload

    def read_stock_position(self, sku):
        return self.get_json(stock_key(self.config.cache_prefix, sku))

    def write_order_summary(self, order, ttl_seconds=None):
        payload = {
            "id": int(order["id"]),
            "customer_ref": order.get("customer_ref"),
            "status": order.get("status"),
            "status_code": int(order["status_code"]),
            "total_cents": int(order["total_cents"]),
            "currency": order.get("currency") or "USD",
            "lines": order.get("lines") or [],
        }
        key = order_key(self.config.cache_prefix, payload["id"])
        ttl = ttl_seconds or self.config.order_ttl_seconds
        self.set_json(key, payload, ttl)
        return key, payload

    def read_order_summary(self, order_id):
        return self.get_json(order_key(self.config.cache_prefix, order_id))

    def write_many_json(self, entries):
        """Pipeline a list of (key, payload, ttl) and report each result."""
        prepared = [
            (key, stable_json(payload), validate_ttl(ttl))
            for key, payload, ttl in entries
        ]

        def run(client):
            pipe = client.pipeline(transaction=False)
            try:
                for key, body, ttl in prepared:
                    pipe.set(key, body, ex=ttl)
                return pipe.execute()
            finally:
                try:
                    pipe.reset()
                except Exception:
                    pass

        results = self._call("write_many", run)
        written = sum(1 for item in results if item)
        self.metrics.increment("redis_keys_written", amount=written)
        return {
            "requested": len(prepared),
            "written": written,
            "failed_keys": [
                prepared[index][0]
                for index, item in enumerate(results) if not item
            ],
        }

    def read_many_json(self, keys):
        if not keys:
            return {}
        values = self._call("read_many", lambda client: client.mget(keys))
        found = {}
        for key, raw in zip(keys, values):
            if raw is None:
                self.metrics.increment("redis_cache_misses")
                continue
            self.metrics.increment("redis_cache_hits")
            found[key] = json.loads(raw)
        return found

    def info_summary(self):
        info = self._call("info", lambda client: client.info())
        keys = ("redis_version", "uptime_in_seconds", "connected_clients",
                "used_memory_human", "keyspace_hits", "keyspace_misses")
        return {name: info.get(name) for name in keys if name in info}

    def key_count(self, pattern=None):
        match = pattern or ("%s:*" % self.config.cache_prefix)
        cursor = 0
        total = 0

        def scan(client):
            nonlocal cursor, total
            while True:
                cursor, batch = client.scan(
                    cursor=cursor, match=match, count=200
                )
                total += len(batch)
                if int(cursor) == 0:
                    return total

        return self._call("scan", scan)
