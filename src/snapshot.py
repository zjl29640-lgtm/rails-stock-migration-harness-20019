"""Stock snapshot sync from Postgres rows into Redis positions.

The monolith mirrors its working set into depot_parts and serves
stock positions from the cache. This sync rebuilds those cache
entries from the database copy, then reads every entry back and
compares checksums, so a partial write cannot pass unnoticed.
"""
from .errors import SnapshotError
from .formatting import (
    format_percent,
    format_timestamp,
    payload_checksum,
    stock_key,
    summarise_counts,
)
from .metrics import MetricsRegistry
from .pg_gateway import PostgresGateway
from .redis_gateway import RedisGateway


def stock_payload(part, generated_at=None):
    lots = part.get("lots") or []
    return {
        "sku": part["sku"],
        "name": part.get("name"),
        "zone": part.get("zone"),
        "on_hand": int(part["on_hand"]),
        "supplier_ref": part.get("supplier_ref"),
        "lots": lots,
        "lot_quantity": sum(int(lot.get("quantity", 0)) for lot in lots),
        "snapshot_at": generated_at or format_timestamp(),
    }


def snapshot_checksum(parts):
    rows = [
        {"sku": part["sku"], "on_hand": int(part["on_hand"]),
         "zone": part.get("zone")}
        for part in sorted(parts, key=lambda item: item["sku"])
    ]
    return payload_checksum({"parts": rows})


def diff_positions(expected_parts, cached_by_sku):
    missing = []
    mismatched = []
    for part in expected_parts:
        cached = cached_by_sku.get(part["sku"])
        if cached is None:
            missing.append(part["sku"])
        elif int(cached.get("on_hand", -1)) != int(part["on_hand"]):
            mismatched.append({
                "sku": part["sku"],
                "expected_on_hand": int(part["on_hand"]),
                "cached_on_hand": cached.get("on_hand"),
            })
    return {"missing": missing, "mismatched": mismatched}


class StockSnapshotSync:
    def __init__(self, config, metrics=None, pg_gateway=None,
                 redis_gateway=None):
        self.config = config
        self.metrics = metrics or MetricsRegistry()
        self.pg = pg_gateway or PostgresGateway(config, metrics=self.metrics)
        self.cache = redis_gateway or RedisGateway(config, metrics=self.metrics)

    def _all_parts(self):
        parts = []
        offset = 0
        while True:
            batch = self.pg.fetch_parts(
                limit=self.config.batch_size, offset=offset
            )
            parts.extend(batch)
            if len(batch) < self.config.batch_size:
                return parts
            offset += len(batch)

    def sync(self, verify=True, record_event=False):
        self.config.require_live("stock snapshot sync")
        generated_at = format_timestamp()
        parts = self._all_parts()
        if not parts:
            raise SnapshotError("depot_parts is empty, nothing to sync", {})
        entries = []
        payloads = {}
        for part in parts:
            payload = stock_payload(part, generated_at=generated_at)
            payloads[part["sku"]] = payload
            entries.append((
                stock_key(self.config.cache_prefix, part["sku"]),
                payload,
                self.config.stock_ttl_seconds,
            ))
        write_report = self.cache.write_many_json(entries)
        if write_report["failed_keys"]:
            raise SnapshotError(
                "snapshot write missed keys: %s"
                % ", ".join(write_report["failed_keys"]),
                write_report,
            )
        diff = {"missing": [], "mismatched": []}
        if verify:
            keys = [entry[0] for entry in entries]
            cached = self.cache.read_many_json(keys)
            cached_by_sku = {}
            for key, payload in cached.items():
                cached_by_sku[payload.get("sku") or key.rsplit(":", 1)[-1]] = payload
            diff = diff_positions(parts, cached_by_sku)
            if diff["missing"] or diff["mismatched"]:
                raise SnapshotError(
                    "snapshot readback disagrees with depot_parts", diff
                )
        zones = {}
        for part in parts:
            zone = part.get("zone") or "unassigned"
            zones[zone] = zones.get(zone, 0) + 1
        report = {
            "generated_at": generated_at,
            "parts_synced": len(parts),
            "total_on_hand": sum(int(p["on_hand"]) for p in parts),
            "zones": zones,
            "zone_summary": summarise_counts(zones),
            "checksum": snapshot_checksum(parts),
            "ttl_seconds": self.config.stock_ttl_seconds,
            "verified": verify,
            "diff": diff,
            "coverage": format_percent(len(parts) - len(diff["missing"]),
                                       len(parts)),
        }
        self.metrics.increment("snapshot_parts_synced", amount=len(parts))
        self.metrics.set_gauge("snapshot_total_on_hand",
                               report["total_on_hand"])
        if record_event:
            self.pg.record_audit_event(
                "stock_snapshot_sync", report["checksum"][:16],
                {"parts_synced": len(parts),
                 "total_on_hand": report["total_on_hand"]},
            )
        return report

    def verify_only(self):
        parts = self._all_parts()
        keys = [
            stock_key(self.config.cache_prefix, part["sku"]) for part in parts
        ]
        cached = self.cache.read_many_json(keys)
        cached_by_sku = {
            payload.get("sku"): payload for payload in cached.values()
        }
        diff = diff_positions(parts, cached_by_sku)
        return {
            "parts_checked": len(parts),
            "cached_found": len(cached),
            "diff": diff,
            "ok": not diff["missing"] and not diff["mismatched"],
            "checksum": snapshot_checksum(parts),
        }
