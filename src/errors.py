"""Typed failures for the depot operations tooling.

Every layer of the package raises one of these instead of leaking a
driver exception or a bare ValueError, so the CLI can print a stable
machine readable shape and the probe can tell a configuration problem
apart from a service that is simply not answering yet.
"""


class OpsError(Exception):
    """Base class carrying a stable code plus structured context."""

    code = "ops_error"
    exit_status = 1

    def __init__(self, message, context=None):
        super().__init__(message)
        self.message = message
        self.context = dict(context or {})

    def to_dict(self):
        payload = {"error": self.code, "message": self.message}
        if self.context:
            payload["context"] = self.context
        return payload

    def with_context(self, **extra):
        merged = dict(self.context)
        merged.update(extra)
        return type(self)(self.message, merged)


class ConfigError(OpsError):
    """Environment or URL settings that cannot be used as given."""

    code = "config_error"
    exit_status = 2


class ValidationError(OpsError):
    """A depot value that breaks a domain rule before any IO happens."""

    code = "validation_error"
    exit_status = 2

    def __init__(self, field, message, value=None):
        context = {"field": field}
        if value is not None:
            context["value"] = repr(value)[:120]
        super().__init__("%s: %s" % (field, message), context)
        self.field = field


class DatabaseUnavailable(OpsError):
    """The Postgres service could not be reached or queried."""

    code = "database_unavailable"
    exit_status = 3


class CacheUnavailable(OpsError):
    """The Redis service could not be reached or queried."""

    code = "cache_unavailable"
    exit_status = 3


class ApiUnavailable(OpsError):
    """The HTTP api service did not answer its health route."""

    code = "api_unavailable"
    exit_status = 3


class ProbeFailure(OpsError):
    """One or more live checks failed while live mode was required."""

    code = "probe_failure"
    exit_status = 4

    def __init__(self, failed_checks, report=None):
        self.failed_checks = list(failed_checks)
        context = {"failed_checks": self.failed_checks}
        if report is not None:
            context["report"] = report
        super().__init__(
            "live probe failed: %s" % ", ".join(self.failed_checks), context
        )


class SnapshotError(OpsError):
    """A stock snapshot could not be written or read back intact."""

    code = "snapshot_error"
    exit_status = 5


class WarmupError(OpsError):
    """Cache warmup finished with entries that did not verify."""

    code = "warmup_error"
    exit_status = 5


class AuditMismatch(OpsError):
    """Reservation audit found rows that disagree with each other."""

    code = "audit_mismatch"
    exit_status = 6

    def __init__(self, findings):
        self.findings = list(findings)
        errors = [f for f in self.findings if f.get("severity") == "error"]
        super().__init__(
            "reservation audit found %d error findings" % len(errors),
            {"error_count": len(errors), "finding_count": len(self.findings)},
        )


class RetryExhausted(OpsError):
    """A retryable operation used up every attempt in its policy."""

    code = "retry_exhausted"
    exit_status = 3

    def __init__(self, operation, attempts, last_error):
        self.operation = operation
        self.attempts = attempts
        self.last_error = last_error
        super().__init__(
            "%s failed after %d attempts: %s" % (operation, attempts, last_error),
            {"operation": operation, "attempts": attempts},
        )


def exit_status_for(error):
    """Map any exception to the CLI exit status it should produce."""
    if isinstance(error, OpsError):
        return error.exit_status
    if isinstance(error, (ValueError, TypeError, KeyError)):
        return 2
    return 1


def describe(error):
    """Render an exception as the dict the CLI prints with --json."""
    if isinstance(error, OpsError):
        return error.to_dict()
    return {"error": type(error).__name__, "message": str(error)}


def is_unavailable(error):
    """True when the failure means a backing service is not answering."""
    return isinstance(
        error, (DatabaseUnavailable, CacheUnavailable, ApiUnavailable)
    )
