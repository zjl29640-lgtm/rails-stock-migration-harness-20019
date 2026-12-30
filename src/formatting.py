"""Rendering helpers for reports, cache keys, and money values.

The JSON contract of the monolith carries integer cents and named
statuses. Operations output mirrors that contract so a snapshot entry
read back from Redis can be compared field by field with the row it
came from, without float rounding anywhere in the path.
"""
import hashlib
import json
from datetime import datetime, timezone

from .validation import status_name_for_code, validate_key_prefix, validate_sku

STATUS_LABELS = {
    "pending": "Pending",
    "reserved": "Reserved",
    "fulfilled": "Fulfilled",
    "cancelled": "Cancelled",
    "quarantined": "Quarantined",
}


def format_cents(cents, currency="USD"):
    sign = "-" if cents < 0 else ""
    whole, fraction = divmod(abs(int(cents)), 100)
    return "%s%s %s.%02d" % (sign, currency, format(whole, ","), fraction)


def format_quantity(quantity, unit="units"):
    return "%s %s" % (format(int(quantity), ","), unit)


def format_percent(part, whole, digits=1):
    if whole == 0:
        return "0.0%"
    return "%.*f%%" % (digits, 100.0 * part / whole)


def format_duration(seconds):
    if seconds < 1:
        return "%dms" % round(seconds * 1000)
    if seconds < 60:
        return "%.2fs" % seconds
    minutes, rest = divmod(seconds, 60)
    return "%dm %.1fs" % (int(minutes), rest)


def format_timestamp(moment=None):
    current = moment or datetime.now(timezone.utc)
    if current.tzinfo is None:
        current = current.replace(tzinfo=timezone.utc)
    return current.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def status_label(status):
    return STATUS_LABELS.get(status, str(status).title())


def order_status_text(row):
    name = row.get("status") or status_name_for_code(row.get("status_code", 9))
    return "%s (%s)" % (status_label(name), name)


def stable_json(payload):
    return json.dumps(payload, sort_keys=True, separators=(",", ":"))


def pretty_json(payload):
    return json.dumps(payload, indent=2, sort_keys=True)


def payload_checksum(payload):
    return hashlib.sha256(stable_json(payload).encode("utf-8")).hexdigest()


def short_checksum(payload, length=12):
    return payload_checksum(payload)[:length]


def stock_key(prefix, sku):
    return "%s:stock:%s" % (validate_key_prefix(prefix), validate_sku(sku))


def order_key(prefix, order_id):
    return "%s:order:%d" % (validate_key_prefix(prefix), int(order_id))


def reservation_key(prefix, reservation_id):
    return "%s:reservation:%d" % (
        validate_key_prefix(prefix), int(reservation_id)
    )


def catalog_key(prefix, zone=None):
    base = "%s:catalog" % validate_key_prefix(prefix)
    if zone:
        slug = "-".join(str(zone).strip().lower().split())
        return "%s:zone:%s" % (base, slug)
    return "%s:skus" % base


def probe_key(prefix, token):
    safe = "".join(ch for ch in str(token) if ch.isalnum() or ch in "_-")
    if not safe:
        safe = "probe"
    return "%s:probe:%s" % (validate_key_prefix(prefix), safe[:48])


def render_table(headers, rows):
    text_rows = [[str(cell) for cell in row] for row in rows]
    widths = [len(str(header)) for header in headers]
    for row in text_rows:
        for index, cell in enumerate(row):
            widths[index] = max(widths[index], len(cell))

    def render(cells):
        parts = []
        for index, cell in enumerate(cells):
            parts.append(str(cell).ljust(widths[index]))
        return "  ".join(parts).rstrip()

    lines = [render(headers), render(["-" * width for width in widths])]
    lines.extend(render(row) for row in text_rows)
    return "\n".join(lines)


def summarise_counts(counts):
    ordered = sorted(counts.items(), key=lambda item: (-item[1], item[0]))
    return ", ".join("%s=%d" % (name, value) for name, value in ordered)


def truncate(text, limit=80):
    value = str(text)
    if len(value) <= limit:
        return value
    return value[: max(0, limit - 3)] + "..."
