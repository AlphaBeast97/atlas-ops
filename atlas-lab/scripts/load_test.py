#!/usr/bin/env python3
"""Generate bounded HTTP traffic for the Atlas lab's private NodePort Services."""

from __future__ import annotations

import argparse
import ipaddress
import math
import time
import urllib.error
import urllib.request
from collections import Counter
from concurrent.futures import Future, ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path
from urllib.parse import urlsplit

REQUEST_TIMEOUT_SECONDS = 2.5
MAX_DURATION_SECONDS = 600
MAX_REQUESTS_PER_SECOND = 100.0
MAX_IN_FLIGHT_PER_SITE = 64
RECOVERY_WINDOW_SECONDS = 10.0
MAX_SUCCESS_SAMPLE_GAP_SECONDS = 3.0
NODEPORT_MIN = 30000
NODEPORT_MAX = 32767
RESPONSE_READ_LIMIT_BYTES = 65536


@dataclass(frozen=True)
class RequestSample:
    success: bool
    status_code: int | None
    error: str | None
    latency_ms: float
    completed_at: float


@dataclass(frozen=True)
class EndpointResult:
    name: str
    url: str
    samples: list[RequestSample]
    recovery_seconds: float | None
    had_failure_after_fault: bool
    duration_cap_reached: bool
    elapsed_seconds: float


def validate_private_nodeport_url(url: str) -> None:
    parsed = urlsplit(url)
    if parsed.scheme != "http" or parsed.username or parsed.password:
        raise ValueError("Targets must be plain HTTP URLs without credentials.")
    if parsed.path not in ("", "/") or parsed.query or parsed.fragment:
        raise ValueError("Targets must use the Service root URL without query or fragment.")
    if parsed.hostname is None:
        raise ValueError("Targets must include an IP address and NodePort.")
    try:
        port = parsed.port
    except ValueError as exc:
        raise ValueError("Targets must include a valid NodePort.") from exc
    if port is None:
        raise ValueError("Targets must include an IP address and NodePort.")

    try:
        address = ipaddress.ip_address(parsed.hostname)
    except ValueError as exc:
        raise ValueError("Targets must use a private IP address, not a hostname.") from exc

    if not (address.is_private or address.is_loopback):
        raise ValueError("Targets outside private or loopback address space are not allowed.")
    if not NODEPORT_MIN <= port <= NODEPORT_MAX:
        raise ValueError("Targets must use a Kubernetes NodePort (30000-32767).")


def read_fault_timestamp(path: Path | None) -> float | None:
    if path is None:
        return None
    try:
        content = path.read_text(encoding="ascii").strip()
    except FileNotFoundError:
        return None
    if not content:
        return None
    try:
        return float(content)
    except ValueError as exc:
        raise ValueError(f"Invalid failure timestamp in {path}.") from exc


class RecoveryTracker:
    def __init__(self) -> None:
        self._success_window_started: float | None = None
        self._last_success_at: float | None = None
        self.recovery_seconds: float | None = None
        self.had_failure = False

    def record(
        self, sample: RequestSample, fault_started_at: float | None
    ) -> None:
        if fault_started_at is None or sample.completed_at < fault_started_at:
            return

        if not sample.success:
            self.had_failure = True
            self._success_window_started = None
            self._last_success_at = None
            return

        if not self.had_failure:
            return

        if (
            self._success_window_started is None
            or self._last_success_at is None
            or sample.completed_at - self._last_success_at
            > MAX_SUCCESS_SAMPLE_GAP_SECONDS
        ):
            self._success_window_started = sample.completed_at
        self._last_success_at = sample.completed_at

        if (
            self.recovery_seconds is None
            and sample.completed_at - self._success_window_started
            >= RECOVERY_WINDOW_SECONDS
        ):
            self.recovery_seconds = sample.completed_at - fault_started_at


def percentile(values: list[float], percentile_value: float) -> float | None:
    if not values:
        return None
    ordered = sorted(values)
    index = max(0, math.ceil(percentile_value * len(ordered)) - 1)
    return ordered[index]


def validate_run_limits(duration_seconds: int, requests_per_second: float) -> None:
    if not 1 <= duration_seconds <= MAX_DURATION_SECONDS:
        raise ValueError(
            f"Duration must be between 1 and {MAX_DURATION_SECONDS} seconds."
        )
    if (
        not math.isfinite(requests_per_second)
        or not 0 < requests_per_second <= MAX_REQUESTS_PER_SECOND
    ):
        raise ValueError(
            "Request rate must be greater than 0 and at most "
            f"{MAX_REQUESTS_PER_SECOND} requests/second."
        )


def summarize_samples(samples: list[RequestSample]) -> dict[str, object]:
    successes = sum(sample.success for sample in samples)
    failures = len(samples) - successes
    latencies = [sample.latency_ms for sample in samples]
    failure_kinds = Counter(
        f"HTTP {sample.status_code}"
        if sample.status_code is not None
        else (sample.error or "request error")
        for sample in samples
        if not sample.success
    )
    return {
        "requests": len(samples),
        "successes": successes,
        "failures": failures,
        "failure_percent": (failures / len(samples) * 100) if samples else 0.0,
        "p50_ms": percentile(latencies, 0.50),
        "p95_ms": percentile(latencies, 0.95),
        "max_ms": max(latencies) if latencies else None,
        "failure_kinds": failure_kinds,
    }


def make_request(url: str) -> RequestSample:
    started = time.monotonic()
    status_code: int | None = None
    error: str | None = None
    success = False
    request = urllib.request.Request(
        url,
        headers={"User-Agent": "atlas-lab-resilience-test/1.0"},
    )
    try:
        with urllib.request.urlopen(request, timeout=REQUEST_TIMEOUT_SECONDS) as response:
            status_code = response.status
            response.read(RESPONSE_READ_LIMIT_BYTES)
            success = 200 <= response.status < 300
    except urllib.error.HTTPError as exc:
        status_code = exc.code
        error = str(exc.reason)
        exc.close()
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        error = str(exc)

    return RequestSample(
        success=success,
        status_code=status_code,
        error=error,
        latency_ms=(time.monotonic() - started) * 1000,
        completed_at=time.time(),
    )


def run_endpoint(
    name: str,
    url: str,
    duration_seconds: int,
    requests_per_second: float,
    fault_marker: Path | None,
    stop_file: Path | None,
) -> EndpointResult:
    interval = 1.0 / requests_per_second
    started_at = time.monotonic()
    ends_at = time.monotonic() + duration_seconds
    next_request_at = time.monotonic()
    pending: set[Future[RequestSample]] = set()
    samples: list[RequestSample] = []
    tracker = RecoveryTracker()
    last_fault_timestamp: float | None = None

    def record_completed(completed: set[Future[RequestSample]]) -> None:
        nonlocal last_fault_timestamp
        completed_samples = sorted(
            (future.result() for future in completed),
            key=lambda sample: sample.completed_at,
        )
        for future in completed:
            pending.remove(future)
        for sample in completed_samples:
            samples.append(sample)
            marker_timestamp = read_fault_timestamp(fault_marker)
            if marker_timestamp is not None:
                last_fault_timestamp = marker_timestamp
            tracker.record(sample, last_fault_timestamp)

    with ThreadPoolExecutor(max_workers=MAX_IN_FLIGHT_PER_SITE) as executor:
        while time.monotonic() < ends_at and (
            stop_file is None or not stop_file.exists()
        ):
            now = time.monotonic()
            completed = {future for future in pending if future.done()}
            if completed:
                record_completed(completed)
                now = time.monotonic()

            if now >= next_request_at and len(pending) < MAX_IN_FLIGHT_PER_SITE:
                pending.add(executor.submit(make_request, url))
                next_request_at = max(next_request_at + interval, now + interval)
                continue

            sleep_for = 0.05
            if pending and len(pending) >= MAX_IN_FLIGHT_PER_SITE:
                sleep_for = min(sleep_for, 0.02)
            elif now < next_request_at:
                sleep_for = min(sleep_for, next_request_at - now)
            time.sleep(max(sleep_for, 0.001))

        while pending:
            completed = {future for future in pending if future.done()}
            if completed:
                record_completed(completed)
            else:
                time.sleep(0.02)

    return EndpointResult(
        name=name,
        url=url,
        samples=samples,
        recovery_seconds=tracker.recovery_seconds,
        had_failure_after_fault=tracker.had_failure,
        duration_cap_reached=(
            time.monotonic() >= ends_at
            and (stop_file is None or not stop_file.exists())
        ),
        elapsed_seconds=time.monotonic() - started_at,
    )


def print_result(
    result: EndpointResult, fault_injected: bool, target_rate: float
) -> bool:
    summary = summarize_samples(result.samples)
    p50 = summary["p50_ms"]
    p95 = summary["p95_ms"]
    maximum = summary["max_ms"]
    print(f"\n{result.name}: {result.url}")
    print(
        f"  Requests: {summary['requests']} total, "
        f"{summary['successes']} successful, {summary['failures']} failed "
        f"({summary['failure_percent']:.2f}% failed)"
    )
    observed_rate = (
        summary["requests"] / result.elapsed_seconds
        if result.elapsed_seconds > 0
        else 0.0
    )
    print(
        f"  Throughput: {observed_rate:.1f} requests/second observed "
        f"(target {target_rate:g}/second)"
    )
    print(
        "  Latency: "
        f"p50={p50:.1f} ms, p95={p95:.1f} ms, max={maximum:.1f} ms"
        if p50 is not None and p95 is not None and maximum is not None
        else "  Latency: no completed requests"
    )
    failure_kinds = summary["failure_kinds"]
    if failure_kinds:
        print(
            "  Failure details: "
            + ", ".join(
                f"{kind}={count}" for kind, count in sorted(failure_kinds.items())
            )
        )
    if fault_injected and result.had_failure_after_fault:
        if result.recovery_seconds is None:
            print(
                "  Sustained recovery: no 10-second all-success window was observed."
            )
        else:
            print(
                f"  Sustained recovery: "
                f"{result.recovery_seconds:.1f} seconds after injection "
                f"(10 seconds of successful responses)."
            )
    elif fault_injected:
        print(
            "  No failed response observed after injection; sustained recovery "
            "time is not applicable."
        )
    return summary["failures"] == 0 and summary["requests"] > 0


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--hearthside-url", required=True)
    parser.add_argument("--ridgeline-url", required=True)
    parser.add_argument(
        "--scenario",
        required=True,
        choices=("load", "pod-loss", "site-outage"),
    )
    parser.add_argument("--duration", required=True, type=int)
    parser.add_argument("--rate", required=True, type=float)
    parser.add_argument("--fault-marker", type=Path)
    parser.add_argument("--stop-file", type=Path)
    parser.add_argument("--fail-on-errors", action="store_true")
    parser.add_argument("--require-recovery", action="store_true")
    args = parser.parse_args()

    try:
        validate_run_limits(args.duration, args.rate)
        validate_private_nodeport_url(args.hearthside_url)
        validate_private_nodeport_url(args.ridgeline_url)
    except ValueError as exc:
        parser.error(str(exc))
    return args


def main() -> int:
    args = parse_args()
    fault_started_at = read_fault_timestamp(args.fault_marker)
    fault_injected = fault_started_at is not None
    print(
        f"Scenario: {args.scenario}; duration cap: {args.duration}s; "
        f"rate cap: {args.rate:g} requests/second per website."
    )
    if args.stop_file is not None:
        print("Traffic stops when the scenario ends or the duration cap is reached.")

    with ThreadPoolExecutor(max_workers=2) as executor:
        futures = [
            executor.submit(
                run_endpoint,
                "Hearthside Coffee",
                args.hearthside_url,
                args.duration,
                args.rate,
                args.fault_marker,
                args.stop_file,
            ),
            executor.submit(
                run_endpoint,
                "Ridgeline Supply",
                args.ridgeline_url,
                args.duration,
                args.rate,
                args.fault_marker,
                args.stop_file,
            ),
        ]
        results = [future.result() for future in futures]

    print("\nMeasured request results (errors are reported, not hidden):")
    report_fault = fault_injected or read_fault_timestamp(args.fault_marker) is not None
    all_requests_succeeded = True
    recovery_missing = False
    duration_cap_reached = False
    requests_missing = False
    for result in results:
        requests_succeeded = print_result(result, report_fault, args.rate)
        all_requests_succeeded = all_requests_succeeded and requests_succeeded
        if result.had_failure_after_fault and result.recovery_seconds is None:
            recovery_missing = True
        requests_missing = requests_missing or not result.samples
        duration_cap_reached = duration_cap_reached or result.duration_cap_reached
    if requests_missing:
        print("ERROR: At least one website produced no completed requests.")
    if args.stop_file is not None and duration_cap_reached:
        print(
            "WARNING: The load duration cap was reached before the scenario requested "
            "traffic to stop; later recovery is not included."
        )
    if args.fail_on_errors and not all_requests_succeeded:
        return 1
    if args.require_recovery and (
        recovery_missing or duration_cap_reached or requests_missing
    ):
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
