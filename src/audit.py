"""Reservation audit across orders, reservations, and parts.

The audit reads the mirrored depot tables and checks the invariants
the reservation flow is supposed to hold: allocations match order
lines, idempotency keys are unique among live reservations, cancelled
reservations hold no claim on stock, and no part sits below zero.
Findings carry a severity so warnings never mask real errors.
"""
from collections import Counter, defaultdict

from .errors import AuditMismatch
from .formatting import format_timestamp, summarise_counts
from .metrics import MetricsRegistry
from .pg_gateway import PostgresGateway
from .validation import status_name_for_code


def _finding(severity, code, subject, detail):
    return {"severity": severity, "code": code,
            "subject": str(subject), "detail": detail}


def allocation_totals(reservation):
    totals = Counter()
    for alloc in reservation.get("allocations") or []:
        totals[alloc["sku"]] += int(alloc["quantity"])
    return dict(totals)


def line_totals(order):
    totals = Counter()
    for line in order.get("lines") or []:
        totals[line["sku"]] += int(line["quantity"])
    return dict(totals)


def audit_rows(parts, orders, reservations):
    findings = []
    part_by_sku = {part["sku"]: part for part in parts}
    order_by_id = {order["id"]: order for order in orders}

    for part in parts:
        if int(part["on_hand"]) < 0:
            findings.append(_finding(
                "error", "negative_on_hand", part["sku"],
                "on_hand is %d" % part["on_hand"],
            ))
        lot_total = sum(
            int(lot.get("quantity", 0)) for lot in part.get("lots") or []
        )
        if part.get("lots") and lot_total != int(part["on_hand"]):
            findings.append(_finding(
                "warning", "lot_total_differs", part["sku"],
                "lots sum to %d, on_hand is %d" % (lot_total, part["on_hand"]),
            ))

    for order in orders:
        named = order.get("status")
        expected = status_name_for_code(order["status_code"])
        if named and named != expected and expected != "quarantined":
            findings.append(_finding(
                "error", "status_name_mismatch", order["id"],
                "status %s disagrees with code %d"
                % (named, order["status_code"]),
            ))
        if expected == "quarantined" and named not in (None, "quarantined"):
            findings.append(_finding(
                "error", "quarantine_not_marked", order["id"],
                "legacy code %d should stay quarantined"
                % order["status_code"],
            ))
        for line in order.get("lines") or []:
            if line["sku"] not in part_by_sku:
                findings.append(_finding(
                    "warning", "unknown_line_sku", order["id"],
                    "line sku %s has no part row" % line["sku"],
                ))

    live_keys = defaultdict(list)
    for reservation in reservations:
        order = order_by_id.get(reservation["order_id"])
        if order is None:
            findings.append(_finding(
                "error", "orphan_reservation", reservation["id"],
                "order %d does not exist" % reservation["order_id"],
            ))
            continue
        key = reservation.get("idempotency_key")
        if key and reservation["status"] != "cancelled":
            live_keys[key].append(reservation["id"])
        if reservation["status"] == "reserved":
            allocated = allocation_totals(reservation)
            wanted = line_totals(order)
            if allocated != wanted:
                findings.append(_finding(
                    "error", "allocation_mismatch", reservation["id"],
                    "allocated %s, order lines %s" % (allocated, wanted),
                ))
            if order.get("status") not in (None, "reserved", "fulfilled"):
                findings.append(_finding(
                    "warning", "order_not_reserved", reservation["id"],
                    "order %d status is %s"
                    % (order["id"], order.get("status")),
                ))
        for alloc in reservation.get("allocations") or []:
            if alloc["sku"] not in part_by_sku:
                findings.append(_finding(
                    "error", "unknown_allocation_sku", reservation["id"],
                    "allocation sku %s has no part row" % alloc["sku"],
                ))

    for key, ids in sorted(live_keys.items()):
        if len(ids) > 1:
            findings.append(_finding(
                "error", "duplicate_idempotency_key", key,
                "live reservations %s share one key" % ids,
            ))

    return findings


def summarise_findings(findings):
    by_severity = Counter(f["severity"] for f in findings)
    by_code = Counter(f["code"] for f in findings)
    return {
        "finding_count": len(findings),
        "error_count": by_severity.get("error", 0),
        "warning_count": by_severity.get("warning", 0),
        "by_code": dict(sorted(by_code.items())),
        "code_summary": summarise_counts(dict(by_code)) if by_code else "none",
    }


class ReservationAudit:
    def __init__(self, config, metrics=None, pg_gateway=None):
        self.config = config
        self.metrics = metrics or MetricsRegistry()
        self.pg = pg_gateway or PostgresGateway(config, metrics=self.metrics)

    def run(self, raise_on_error=False, record_event=False):
        self.config.require_live("reservation audit")
        parts = self.pg.fetch_parts(limit=10000)
        orders = self.pg.fetch_orders(limit=10000)
        reservations = self.pg.fetch_reservations(limit=10000)
        findings = audit_rows(parts, orders, reservations)
        summary = summarise_findings(findings)
        report = {
            "generated_at": format_timestamp(),
            "parts_checked": len(parts),
            "orders_checked": len(orders),
            "reservations_checked": len(reservations),
            "orders_by_status": self.pg.orders_by_status(),
            "summary": summary,
            "findings": findings,
            "ok": summary["error_count"] == 0,
        }
        self.metrics.increment("audit_findings", amount=len(findings))
        self.metrics.set_gauge("audit_errors", summary["error_count"])
        if record_event:
            self.pg.record_audit_event(
                "reservation_audit", "depot",
                {"error_count": summary["error_count"],
                 "warning_count": summary["warning_count"]},
            )
        if raise_on_error and not report["ok"]:
            raise AuditMismatch(findings)
        return report
