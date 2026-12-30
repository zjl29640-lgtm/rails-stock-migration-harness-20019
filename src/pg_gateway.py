"""Postgres access for depot operations through pg8000.dbapi.

The Ruby gateway mirrors the working set into depot_parts,
depot_orders, depot_reservations, and depot_audit. This gateway reads
those tables back for snapshot, audit, and probe work, and appends
operations events to depot_audit. Connections and cursors are closed
in finally blocks on every path, including driver failures.
"""
import json

import pg8000.dbapi

from .errors import DatabaseUnavailable
from .formatting import stable_json
from .metrics import MetricsRegistry
from .retry import RetryPolicy, run_with_retry
from .validation import (
    validate_limit,
    validate_offset,
    validate_order_row,
    validate_part_row,
    validate_reservation_row,
    validate_sku,
)

PART_COLUMNS = "sku, name, zone, on_hand, supplier_ref, lots"
ORDER_COLUMNS = (
    "id, customer_ref, status_code, status, total_cents, currency, lines"
)
RESERVATION_COLUMNS = "id, order_id, status, allocations, idempotency_key"
COUNTED_TABLES = ("depot_parts", "depot_orders", "depot_reservations",
                  "depot_audit")


def _json_value(value, fallback):
    if value is None:
        return fallback
    if isinstance(value, str):
        try:
            return json.loads(value)
        except ValueError:
            return fallback
    return value


def part_row_to_dict(row):
    return validate_part_row({
        "sku": row[0],
        "name": row[1],
        "zone": row[2],
        "on_hand": row[3],
        "supplier_ref": row[4],
        "lots": _json_value(row[5], []),
    })


def order_row_to_dict(row):
    return validate_order_row({
        "id": row[0],
        "customer_ref": row[1],
        "status_code": row[2],
        "status": row[3],
        "total_cents": row[4],
        "currency": row[5],
        "lines": _json_value(row[6], []),
    })


def reservation_row_to_dict(row):
    return validate_reservation_row({
        "id": row[0],
        "order_id": row[1],
        "status": row[2],
        "allocations": _json_value(row[3], []),
        "idempotency_key": row[4],
    })


class PostgresGateway:
    """Short lived connections, one per operation, always closed."""

    def __init__(self, config, metrics=None, connect=None):
        self.config = config
        self.settings = config.database
        self.metrics = metrics or MetricsRegistry()
        self._connect_override = connect
        self.retry_policy = RetryPolicy.from_config(config)

    def _open(self):
        if self._connect_override is not None:
            return self._connect_override(self.settings)
        try:
            return pg8000.dbapi.connect(
                user=self.settings.user,
                password=self.settings.password,
                host=self.settings.host,
                port=self.settings.port,
                database=self.settings.database,
                timeout=self.settings.timeout_seconds,
            )
        except Exception as error:
            raise DatabaseUnavailable(
                "postgres connect failed for %s:%d/%s: %s"
                % (self.settings.host, self.settings.port,
                   self.settings.database, error),
                {"host": self.settings.host, "port": self.settings.port},
            )

    def _query(self, operation, sql, params=(), write=False):
        def attempt():
            connection = self._open()
            try:
                cursor = connection.cursor()
                try:
                    with self.metrics.timer("pg_query_seconds",
                                            labels={"op": operation}):
                        cursor.execute(sql, params)
                        rows = []
                        if cursor.description is not None:
                            rows = cursor.fetchall()
                    if write:
                        connection.commit()
                    return rows
                finally:
                    cursor.close()
            except DatabaseUnavailable:
                raise
            except Exception as error:
                try:
                    connection.rollback()
                except Exception:
                    pass
                raise DatabaseUnavailable(
                    "postgres %s failed: %s" % (operation, error),
                    {"operation": operation},
                )
            finally:
                connection.close()

        outcome = run_with_retry(
            "postgres %s" % operation, attempt, policy=self.retry_policy
        )
        self.metrics.increment("pg_queries", labels={"op": operation})
        return outcome.value

    def ping(self):
        rows = self._query("ping", "SELECT 1")
        ok = bool(rows) and int(rows[0][0]) == 1
        self.metrics.set_gauge("pg_up", 1 if ok else 0)
        return {"database": "ok" if ok else "error", "host": self.settings.host,
                "database_name": self.settings.database}

    def table_counts(self):
        counts = {}
        for table in COUNTED_TABLES:
            rows = self._query(
                "count_%s" % table, "SELECT COUNT(*) FROM %s" % table
            )
            counts[table] = int(rows[0][0]) if rows else 0
            self.metrics.set_gauge("pg_rows", counts[table],
                                   labels={"table": table})
        return counts

    def fetch_parts(self, limit=1000, offset=0):
        rows = self._query(
            "fetch_parts",
            "SELECT %s FROM depot_parts ORDER BY sku LIMIT %%s OFFSET %%s"
            % PART_COLUMNS,
            (validate_limit(limit, ceiling=10000), validate_offset(offset)),
        )
        parts = [part_row_to_dict(row) for row in rows]
        self.metrics.increment("pg_parts_read", amount=len(parts))
        return parts

    def fetch_part(self, sku):
        rows = self._query(
            "fetch_part",
            "SELECT %s FROM depot_parts WHERE sku = %%s" % PART_COLUMNS,
            (validate_sku(sku),),
        )
        return part_row_to_dict(rows[0]) if rows else None

    def part_on_hand(self, sku):
        part = self.fetch_part(sku)
        return None if part is None else part["on_hand"]

    def fetch_orders(self, limit=1000, offset=0):
        rows = self._query(
            "fetch_orders",
            "SELECT %s FROM depot_orders ORDER BY id LIMIT %%s OFFSET %%s"
            % ORDER_COLUMNS,
            (validate_limit(limit, ceiling=10000), validate_offset(offset)),
        )
        orders = [order_row_to_dict(row) for row in rows]
        self.metrics.increment("pg_orders_read", amount=len(orders))
        return orders

    def fetch_order(self, order_id):
        rows = self._query(
            "fetch_order",
            "SELECT %s FROM depot_orders WHERE id = %%s" % ORDER_COLUMNS,
            (int(order_id),),
        )
        return order_row_to_dict(rows[0]) if rows else None

    def fetch_reservations(self, limit=1000, offset=0):
        rows = self._query(
            "fetch_reservations",
            "SELECT %s FROM depot_reservations ORDER BY id "
            "LIMIT %%s OFFSET %%s" % RESERVATION_COLUMNS,
            (validate_limit(limit, ceiling=10000), validate_offset(offset)),
        )
        reservations = [reservation_row_to_dict(row) for row in rows]
        self.metrics.increment("pg_reservations_read", amount=len(reservations))
        return reservations

    def orders_by_status(self):
        rows = self._query(
            "orders_by_status",
            "SELECT COALESCE(status, 'unmigrated'), COUNT(*) "
            "FROM depot_orders GROUP BY 1 ORDER BY 1",
        )
        return {str(row[0]): int(row[1]) for row in rows}

    def low_stock_parts(self, threshold=10, limit=100):
        rows = self._query(
            "low_stock",
            "SELECT %s FROM depot_parts WHERE on_hand <= %%s "
            "ORDER BY on_hand, sku LIMIT %%s" % PART_COLUMNS,
            (int(threshold), validate_limit(limit)),
        )
        return [part_row_to_dict(row) for row in rows]

    def record_audit_event(self, event_type, subject, details):
        self._query(
            "record_audit",
            "INSERT INTO depot_audit (event_type, subject, details) "
            "VALUES (%s, %s, %s::jsonb)",
            (str(event_type)[:80], str(subject)[:160], stable_json(details)),
            write=True,
        )
        self.metrics.increment("pg_audit_events", labels={"type": event_type})
        return True

    def recent_audit_events(self, limit=20):
        rows = self._query(
            "recent_audit",
            "SELECT event_type, subject, details FROM depot_audit "
            "ORDER BY id DESC LIMIT %s",
            (validate_limit(limit),),
        )
        return [
            {"event_type": row[0], "subject": row[1],
             "details": _json_value(row[2], {})}
            for row in rows
        ]
