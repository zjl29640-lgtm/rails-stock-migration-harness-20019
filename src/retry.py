"""Bounded retry with exponential backoff for live service calls.

Compose healthchecks mean db and cache are usually ready before the
verify service starts, but a cold build can still race the first
connection. Retrying a ping or a read is safe; retrying a write is
only done by callers that pass an idempotent operation.
"""
import random
import time
from dataclasses import dataclass

from .errors import RetryExhausted, is_unavailable


@dataclass(frozen=True)
class RetryPolicy:
    attempts: int = 3
    base_delay: float = 0.2
    max_delay: float = 4.0
    multiplier: float = 2.0
    jitter_ratio: float = 0.25
    seed: int = 20019

    def __post_init__(self):
        if self.attempts < 1 or self.attempts > 20:
            raise ValueError("attempts must be between 1 and 20")
        if self.base_delay < 0 or self.max_delay < self.base_delay:
            raise ValueError("delay bounds are inconsistent")
        if self.multiplier < 1.0:
            raise ValueError("multiplier must be at least 1")
        if not 0.0 <= self.jitter_ratio <= 1.0:
            raise ValueError("jitter_ratio must be between 0 and 1")

    @classmethod
    def from_config(cls, config):
        return cls(
            attempts=config.retry_attempts,
            base_delay=config.retry_base_delay,
        )

    def delay_for(self, attempt, rng=None):
        """Delay before the given retry, attempt counting from 1."""
        if attempt < 1:
            return 0.0
        raw = self.base_delay * (self.multiplier ** (attempt - 1))
        capped = min(raw, self.max_delay)
        if self.jitter_ratio == 0 or capped == 0:
            return capped
        source = rng if rng is not None else random.Random(self.seed + attempt)
        spread = capped * self.jitter_ratio
        return max(0.0, capped + source.uniform(-spread, spread))

    def delays(self):
        rng = random.Random(self.seed)
        return [self.delay_for(n, rng) for n in range(1, self.attempts)]


@dataclass
class RetryOutcome:
    value: object
    attempts_used: int
    delays_slept: list

    def to_dict(self):
        return {
            "attempts_used": self.attempts_used,
            "delays_slept": [round(d, 4) for d in self.delays_slept],
        }


def default_retryable(error):
    return is_unavailable(error) or isinstance(error, (ConnectionError, TimeoutError))


def run_with_retry(operation_name, fn, policy=None, retryable=None,
                   sleep=time.sleep, on_retry=None):
    """Call fn until it succeeds, the policy ends, or error is final."""
    active = policy or RetryPolicy()
    predicate = retryable or default_retryable
    rng = random.Random(active.seed)
    slept = []
    last_error = None
    for attempt in range(1, active.attempts + 1):
        try:
            value = fn()
            return RetryOutcome(value=value, attempts_used=attempt,
                                delays_slept=slept)
        except Exception as error:  # re-raised below when not retryable
            last_error = error
            if attempt >= active.attempts or not predicate(error):
                break
            delay = active.delay_for(attempt, rng)
            if on_retry is not None:
                on_retry(operation_name, attempt, error, delay)
            if delay > 0:
                sleep(delay)
            slept.append(delay)
    if last_error is not None and predicate(last_error) and active.attempts > 1:
        raise RetryExhausted(operation_name, active.attempts, last_error)
    raise last_error


def call_with_retry(operation_name, fn, policy=None, **kwargs):
    """Convenience wrapper returning only the operation value."""
    return run_with_retry(operation_name, fn, policy=policy, **kwargs).value
