"""Cache warmup for stock positions, order summaries, and catalog.

After a cold start the first board reads would otherwise miss every
key. Warmup writes the same payloads the snapshot sync writes, adds
order summaries and a catalog index per zone, then measures the hit
rate by reading a sample back through the normal gateway path.
"""
import hashlib
from collections import defaultdict

from .errors import WarmupError
from .formatting import (
    catalog_key,
    format_percent,
    format_timestamp,
    order_key,
    stock_key,
)
from .metrics import MetricsRegistry
from .pg_gateway import PostgresGateway
from .redis_gateway import RedisGateway
from .snapshot import stock_payload


def ttl_with_jitter(base_ttl, key, spread_ratio=0.1):
    """Deterministic per key jitter so entries do not expire together."""
    digest = hashlib.sha256(key.encode("utf-8")).digest()
    fraction = int.from_bytes(digest[:4], "big") / 0xFFFFFFFF
    spread = base_ttl * spread_ratio
    adjusted = base_ttl + (fraction * 2 - 1) * spread
    return max(1, int(round(adjusted)))


def order_summary_payload(order, generated_at=None):
    return {
        "id": int(order["id"]),
        "customer_ref": order.get("customer_ref"),
        "status": order.get("status"),
        "status_code": int(order["status_code"]),
        "total_cents": int(order["total_cents"]),
        "currency": order.get("currency") or "USD",
        "lines": order.get("lines") or [],
        "warmed_at": generated_at or format_timestamp(),
    }


def catalog_entries(prefix, parts, ttl_seconds, generated_at=None):
    by_zone = defaultdict(list)
    for part in parts:
        by_zone[part.get("zone") or "unassigned"].append(part["sku"])
    entries = []
    all_skus = sorted(part["sku"] for part in parts)
    entries.append((
        catalog_key(prefix),
        {"skus": all_skus, "count": len(all_skus),
         "warmed_at": generated_at or format_timestamp()},
        ttl_seconds,
    ))
    for zone in sorted(by_zone):
        skus = sorted(by_zone[zone])
        entries.append((
            catalog_key(prefix, zone),
            {"zone": zone, "skus": skus, "count": len(skus),
             "warmed_at": generated_at or format_timestamp()},
            ttl_seconds,
        ))
    return entries


class CacheWarmup:
    def __init__(self, config, metrics=None, pg_gateway=None,
                 redis_gateway=None):
        self.config = config
        self.metrics = metrics or MetricsRegistry()
        self.pg = pg_gateway or PostgresGateway(config, metrics=self.metrics)
        self.cache = redis_gateway or RedisGateway(config, metrics=self.metrics)

    def build_entries(self, parts, orders, generated_at=None):
        stamp = generated_at or format_timestamp()
        entries = []
        for part in parts:
            key = stock_key(self.config.cache_prefix, part["sku"])
            entries.append((
                key,
                stock_payload(part, generated_at=stamp),
                ttl_with_jitter(self.config.stock_ttl_seconds, key),
            ))
        for order in orders:
            key = order_key(self.config.cache_prefix, order["id"])
            entries.append((
                key,
                order_summary_payload(order, generated_at=stamp),
                ttl_with_jitter(self.config.order_ttl_seconds, key),
            ))
        entries.extend(catalog_entries(
            self.config.cache_prefix, parts,
            self.config.stock_ttl_seconds, generated_at=stamp,
        ))
        return entries

    def run(self, sample_size=25, record_event=False):
        self.config.require_live("cache warmup")
        generated_at = format_timestamp()
        parts = self.pg.fetch_parts(limit=10000)
        orders = self.pg.fetch_orders(limit=10000)
        if not parts:
            raise WarmupError("depot_parts is empty, nothing to warm", {})
        entries = self.build_entries(parts, orders, generated_at)
        write_report = self.cache.write_many_json(entries)
        if write_report["failed_keys"]:
            raise WarmupError(
                "warmup write missed keys: %s"
                % ", ".join(write_report["failed_keys"]),
                write_report,
            )
        sample_keys = [entry[0] for entry in entries[:sample_size]]
        found = self.cache.read_many_json(sample_keys)
        hit_rate = format_percent(len(found), len(sample_keys))
        if len(found) != len(sample_keys):
            missing = [key for key in sample_keys if key not in found]
            raise WarmupError(
                "warmup sample readback missed keys: %s" % ", ".join(missing),
                {"missing": missing},
            )
        report = {
            "generated_at": generated_at,
            "stock_entries": len(parts),
            "order_entries": len(orders),
            "catalog_entries": len(entries) - len(parts) - len(orders),
            "total_entries": len(entries),
            "sample_checked": len(sample_keys),
            "sample_hits": len(found),
            "hit_rate": hit_rate,
            "prefix": self.config.cache_prefix,
        }
        self.metrics.increment("warmup_entries", amount=len(entries))
        self.metrics.set_gauge("warmup_sample_hits", len(found))
        if record_event:
            self.pg.record_audit_event(
                "cache_warmup", self.config.cache_prefix,
                {"total_entries": len(entries), "hit_rate": hit_rate},
            )
        return report
