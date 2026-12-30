"""In process metrics for one operations command run.

Commands are short lived, so metrics live in memory and are printed
with the JSON report instead of being shipped to a collector. Counters
track rows and keys moved, timers track driver call latency, and
gauges hold the last observed table counts and cache hit figures.
"""
import threading
import time
from contextlib import contextmanager


def _label_key(name, labels):
    if not labels:
        return name
    suffix = ",".join("%s=%s" % (k, labels[k]) for k in sorted(labels))
    return "%s{%s}" % (name, suffix)


def percentile(values, fraction):
    if not values:
        return 0.0
    ordered = sorted(values)
    if len(ordered) == 1:
        return ordered[0]
    rank = fraction * (len(ordered) - 1)
    lower = int(rank)
    upper = min(lower + 1, len(ordered) - 1)
    weight = rank - lower
    return ordered[lower] * (1 - weight) + ordered[upper] * weight


class MetricsRegistry:
    def __init__(self, clock=time.monotonic):
        self._clock = clock
        self._lock = threading.Lock()
        self._counters = {}
        self._gauges = {}
        self._timers = {}
        self._started = clock()

    def increment(self, name, amount=1, labels=None):
        key = _label_key(name, labels)
        with self._lock:
            self._counters[key] = self._counters.get(key, 0) + amount
            return self._counters[key]

    def set_gauge(self, name, value, labels=None):
        key = _label_key(name, labels)
        with self._lock:
            self._gauges[key] = value
        return value

    def observe(self, name, seconds, labels=None):
        key = _label_key(name, labels)
        with self._lock:
            self._timers.setdefault(key, []).append(float(seconds))

    @contextmanager
    def timer(self, name, labels=None):
        started = self._clock()
        try:
            yield self
        finally:
            self.observe(name, self._clock() - started, labels=labels)

    def counter_value(self, name, labels=None):
        with self._lock:
            return self._counters.get(_label_key(name, labels), 0)

    def timer_summary(self, name, labels=None):
        with self._lock:
            values = list(self._timers.get(_label_key(name, labels), []))
        if not values:
            return {"count": 0, "total_seconds": 0.0}
        return {
            "count": len(values),
            "total_seconds": round(sum(values), 6),
            "mean_seconds": round(sum(values) / len(values), 6),
            "p50_seconds": round(percentile(values, 0.50), 6),
            "p95_seconds": round(percentile(values, 0.95), 6),
            "max_seconds": round(max(values), 6),
        }

    def snapshot(self):
        with self._lock:
            counters = dict(sorted(self._counters.items()))
            gauges = dict(sorted(self._gauges.items()))
            timer_names = sorted(self._timers.keys())
        timers = {}
        for key in timer_names:
            name = key.split("{", 1)[0]
            labels = None
            if "{" in key:
                inner = key[key.index("{") + 1:-1]
                labels = dict(pair.split("=", 1) for pair in inner.split(","))
            timers[key] = self.timer_summary(name, labels)
        return {
            "counters": counters,
            "gauges": gauges,
            "timers": timers,
            "elapsed_seconds": round(self._clock() - self._started, 6),
        }

    def render_text(self):
        snap = self.snapshot()
        lines = []
        for name, value in snap["counters"].items():
            lines.append("%s %s" % (name, value))
        for name, value in snap["gauges"].items():
            lines.append("%s %s" % (name, value))
        for name, summary in snap["timers"].items():
            lines.append(
                "%s_count %d" % (name, summary["count"])
            )
            lines.append(
                "%s_total_seconds %s" % (name, summary["total_seconds"])
            )
        lines.append("elapsed_seconds %s" % snap["elapsed_seconds"])
        return "\n".join(lines)

    def merge(self, other):
        snap = other.snapshot()
        for name, value in snap["counters"].items():
            base = name.split("{", 1)[0]
            labels = None
            if "{" in name:
                inner = name[name.index("{") + 1:-1]
                labels = dict(pair.split("=", 1) for pair in inner.split(","))
            self.increment(base, amount=value, labels=labels)
        for name, value in snap["gauges"].items():
            self.set_gauge(name, value)
        return self
