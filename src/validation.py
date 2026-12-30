"""Domain validation shared by every operations entrypoint.

The Ruby monolith owns pricing and reservation rules. This module owns
the smaller set of invariants the operations tooling relies on when it
reads depot rows out of Postgres and writes positions into Redis, so a
malformed row fails loudly here instead of poisoning the cache.
"""
import re

from .errors import ValidationError

SKU_PATTERN = re.compile(r"^[A-Z][A-Z0-9]{1,15}-[A-Z0-9]{1,8}$")
ZONE_PATTERN = re.compile(r"^[A-Za-z][A-Za-z0-9 _\-]{0,31}$")
KEY_PREFIX_PATTERN = re.compile(r"^[a-z][a-z0-9_\-]{0,31}$")
IDEMPOTENCY_PATTERN = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_\-]{2,127}$")
CURRENCY_PATTERN = re.compile(r"^[A-Z]{3}$")

STATUS_BY_CODE = {0: "pending", 1: "reserved", 2: "fulfilled", 3: "cancelled"}
CODE_BY_STATUS = {name: code for code, name in STATUS_BY_CODE.items()}
KNOWN_STATUSES = frozenset(list(STATUS_BY_CODE.values()) + ["quarantined"])
RESERVATION_STATUSES = frozenset(["reserved", "cancelled", "fulfilled"])


def _require_text(field, value, pattern, hint):
    if not isinstance(value, str) or not value.strip():
        raise ValidationError(field, "must be non empty text", value)
    cleaned = value.strip()
    if pattern is not None and not pattern.match(cleaned):
        raise ValidationError(field, hint, value)
    return cleaned


def validate_sku(value, field="sku"):
    return _require_text(
        field, value, SKU_PATTERN, "must look like PUMP-40 or SEAL-KIT"
    )


def validate_zone(value, field="zone"):
    if value is None:
        return None
    return _require_text(field, value, ZONE_PATTERN, "must be a short zone name")


def validate_currency(value, field="currency"):
    return _require_text(
        field, value, CURRENCY_PATTERN, "must be a three letter currency code"
    )


def validate_idempotency_key(value, field="idempotency_key"):
    if value is None:
        return None
    return _require_text(
        field, value, IDEMPOTENCY_PATTERN, "must be 3 to 128 safe characters"
    )


def validate_key_prefix(value, field="cache_prefix"):
    return _require_text(
        field, value, KEY_PREFIX_PATTERN, "must start lowercase, no spaces"
    )


def coerce_int(field, value, minimum=None, maximum=None):
    if isinstance(value, bool):
        raise ValidationError(field, "must be an integer, not a boolean", value)
    try:
        number = int(value)
    except (TypeError, ValueError):
        raise ValidationError(field, "must be an integer", value)
    if isinstance(value, float) and value != number:
        raise ValidationError(field, "must be a whole number", value)
    if minimum is not None and number < minimum:
        raise ValidationError(field, "must be at least %d" % minimum, value)
    if maximum is not None and number > maximum:
        raise ValidationError(field, "must be at most %d" % maximum, value)
    return number


def validate_quantity(value, field="quantity", allow_zero=False):
    return coerce_int(field, value, minimum=0 if allow_zero else 1, maximum=1000000)


def validate_on_hand(value, field="on_hand"):
    return coerce_int(field, value, minimum=0, maximum=100000000)


def validate_cents(value, field="total_cents", allow_negative=False):
    floor = -1000000000 if allow_negative else 0
    return coerce_int(field, value, minimum=floor, maximum=1000000000)


def validate_ttl(value, field="ttl_seconds"):
    return coerce_int(field, value, minimum=1, maximum=86400 * 30)


def validate_limit(value, field="limit", ceiling=1000):
    return coerce_int(field, value, minimum=1, maximum=ceiling)


def validate_offset(value, field="offset"):
    return coerce_int(field, value, minimum=0, maximum=10000000)


def validate_port(value, field="port"):
    return coerce_int(field, value, minimum=1, maximum=65535)


def validate_status_code(value, field="status_code"):
    code = coerce_int(field, value)
    if code not in STATUS_BY_CODE and code != 9:
        raise ValidationError(field, "unknown legacy status code", value)
    return code


def status_name_for_code(code):
    """Named state for a legacy code, quarantined when unmappable."""
    return STATUS_BY_CODE.get(coerce_int("status_code", code), "quarantined")


def validate_status_name(value, field="status", reservation=False):
    name = _require_text(field, value, None, "")
    allowed = RESERVATION_STATUSES if reservation else KNOWN_STATUSES
    if name not in allowed:
        raise ValidationError(field, "unknown status name", value)
    return name


def require_fields(row, fields, field="row"):
    if not isinstance(row, dict):
        raise ValidationError(field, "must be a mapping", type(row).__name__)
    missing = [name for name in fields if name not in row]
    if missing:
        raise ValidationError(field, "missing fields %s" % ", ".join(missing))
    return row


def validate_part_row(row):
    require_fields(row, ["sku", "name", "on_hand"])
    return {
        "sku": validate_sku(row["sku"]),
        "name": _require_text("name", row["name"], None, ""),
        "zone": validate_zone(row.get("zone")),
        "on_hand": validate_on_hand(row["on_hand"]),
        "supplier_ref": row.get("supplier_ref"),
        "lots": validate_lots(row.get("lots") or []),
    }


def validate_lots(lots, field="lots"):
    if not isinstance(lots, list):
        raise ValidationError(field, "must be a list", type(lots).__name__)
    cleaned = []
    for index, lot in enumerate(lots):
        require_fields(lot, ["quantity"], field="%s[%d]" % (field, index))
        entry = dict(lot)
        entry["quantity"] = validate_quantity(
            lot["quantity"], field="%s[%d].quantity" % (field, index),
            allow_zero=True,
        )
        cleaned.append(entry)
    return cleaned


def validate_order_row(row):
    require_fields(row, ["id", "customer_ref", "status_code", "total_cents"])
    status = row.get("status")
    return {
        "id": coerce_int("id", row["id"], minimum=1),
        "customer_ref": _require_text("customer_ref", row["customer_ref"], None, ""),
        "status_code": validate_status_code(row["status_code"]),
        "status": validate_status_name(status) if status else None,
        "total_cents": validate_cents(row["total_cents"]),
        "currency": validate_currency(row.get("currency") or "USD"),
        "lines": validate_order_lines(row.get("lines") or []),
    }


def validate_order_lines(lines, field="lines"):
    if not isinstance(lines, list):
        raise ValidationError(field, "must be a list", type(lines).__name__)
    cleaned = []
    for index, line in enumerate(lines):
        require_fields(
            line, ["sku", "quantity", "unit_price_cents"],
            field="%s[%d]" % (field, index),
        )
        cleaned.append({
            "sku": validate_sku(line["sku"], field="%s[%d].sku" % (field, index)),
            "quantity": validate_quantity(
                line["quantity"], field="%s[%d].quantity" % (field, index)
            ),
            "unit_price_cents": validate_cents(
                line["unit_price_cents"],
                field="%s[%d].unit_price_cents" % (field, index),
            ),
        })
    return cleaned


def validate_reservation_row(row):
    require_fields(row, ["id", "order_id", "status"])
    allocations = row.get("allocations") or []
    if not isinstance(allocations, list):
        raise ValidationError("allocations", "must be a list")
    cleaned_allocations = []
    for index, alloc in enumerate(allocations):
        require_fields(alloc, ["sku", "quantity"], field="allocations[%d]" % index)
        cleaned_allocations.append({
            "sku": validate_sku(alloc["sku"]),
            "quantity": validate_quantity(alloc["quantity"], allow_zero=True),
            "lot_ref": alloc.get("lot_ref") or alloc.get("lot_id"),
        })
    return {
        "id": coerce_int("id", row["id"], minimum=1),
        "order_id": coerce_int("order_id", row["order_id"], minimum=1),
        "status": validate_status_name(row["status"], reservation=True),
        "allocations": cleaned_allocations,
        "idempotency_key": validate_idempotency_key(row.get("idempotency_key")),
    }
