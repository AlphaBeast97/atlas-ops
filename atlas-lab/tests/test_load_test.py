import math
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from scripts.load_test import (
    MAX_DURATION_SECONDS,
    MAX_REQUESTS_PER_SECOND,
    RECOVERY_WINDOW_SECONDS,
    RecoveryTracker,
    RequestSample,
    run_endpoint,
    summarize_samples,
    validate_private_nodeport_url,
    validate_run_limits,
)


class LoadTestMetricsTests(unittest.TestCase):
    def test_runner_issues_requests_at_configured_rate_to_local_service(self):
        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(200)
                self.send_header("Content-Length", "2")
                self.end_headers()
                self.wfile.write(b"ok")

            def log_message(self, format, *args):
                return

        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        server_thread = threading.Thread(target=server.serve_forever, daemon=True)
        server_thread.start()
        try:
            result = run_endpoint(
                "local test",
                f"http://127.0.0.1:{server.server_port}",
                duration_seconds=1,
                requests_per_second=8.0,
                fault_marker=None,
                stop_file=None,
            )
        finally:
            server.shutdown()
            server.server_close()
            server_thread.join()

        self.assertGreaterEqual(len(result.samples), 6)
        self.assertLessEqual(len(result.samples), 12)
        self.assertTrue(all(sample.success for sample in result.samples))

    def test_summary_reports_failure_ratio_and_nearest_rank_latency(self):
        samples = [
            RequestSample(True, 200, None, 10.0, 1.0),
            RequestSample(False, 503, "Service Unavailable", 30.0, 2.0),
            RequestSample(True, 200, None, 20.0, 3.0),
            RequestSample(True, 200, None, 40.0, 4.0),
        ]

        summary = summarize_samples(samples)

        self.assertEqual(summary["requests"], 4)
        self.assertEqual(summary["successes"], 3)
        self.assertEqual(summary["failures"], 1)
        self.assertEqual(summary["failure_percent"], 25.0)
        self.assertEqual(summary["p50_ms"], 20.0)
        self.assertEqual(summary["p95_ms"], 40.0)
        self.assertEqual(summary["failure_kinds"], {"HTTP 503": 1})

    def test_recovery_requires_ten_seconds_without_a_failed_request(self):
        tracker = RecoveryTracker()
        fault_time = 100.0
        tracker.record(RequestSample(True, 200, None, 5.0, 101.0), fault_time)
        tracker.record(RequestSample(True, 200, None, 5.0, 109.0), fault_time)
        tracker.record(RequestSample(False, 503, "Unavailable", 5.0, 110.0), fault_time)
        tracker.record(RequestSample(True, 200, None, 5.0, 112.0), fault_time)
        tracker.record(RequestSample(True, 200, None, 5.0, 114.0), fault_time)
        tracker.record(RequestSample(True, 200, None, 5.0, 116.0), fault_time)
        tracker.record(RequestSample(True, 200, None, 5.0, 118.0), fault_time)
        tracker.record(RequestSample(True, 200, None, 5.0, 120.0), fault_time)
        tracker.record(RequestSample(True, 200, None, 5.0, 112.0 + RECOVERY_WINDOW_SECONDS), fault_time)

        self.assertEqual(tracker.recovery_seconds, 22.0)

    def test_sustained_recovery_is_not_reported_when_no_request_failed(self):
        tracker = RecoveryTracker()
        fault_time = 100.0
        tracker.record(RequestSample(True, 200, None, 5.0, 101.0), fault_time)
        tracker.record(RequestSample(True, 200, None, 5.0, 112.0), fault_time)

        self.assertFalse(tracker.had_failure)
        self.assertIsNone(tracker.recovery_seconds)

    def test_long_sampling_gap_resets_the_success_window(self):
        tracker = RecoveryTracker()
        fault_time = 100.0
        tracker.record(RequestSample(False, 503, "Unavailable", 5.0, 110.0), fault_time)
        tracker.record(RequestSample(True, 200, None, 5.0, 112.0), fault_time)
        tracker.record(RequestSample(True, 200, None, 5.0, 116.0), fault_time)
        tracker.record(RequestSample(True, 200, None, 5.0, 120.0), fault_time)
        tracker.record(RequestSample(True, 200, None, 5.0, 124.0), fault_time)

        self.assertIsNone(tracker.recovery_seconds)

    def test_private_nodeport_url_is_required(self):
        validate_private_nodeport_url("http://192.168.49.2:30080")

        for url in (
            "http://example.com:30080",
            "http://8.8.8.8:30080",
            "http://192.168.49.2:80",
            "https://192.168.49.2:30080",
            "http://192.168.49.2:30080/path",
        ):
            with self.subTest(url=url), self.assertRaises(ValueError):
                validate_private_nodeport_url(url)

    def test_duration_and_rate_caps_reject_unbounded_values(self):
        validate_run_limits(MAX_DURATION_SECONDS, MAX_REQUESTS_PER_SECOND)
        validate_run_limits(600, 50.0)

        for duration, rate in (
            (MAX_DURATION_SECONDS + 1, 1.0),
            (0, 1.0),
            (1, MAX_REQUESTS_PER_SECOND + 0.1),
            (1, 0),
            (1, math.nan),
        ):
            with self.subTest(duration=duration, rate=rate), self.assertRaises(ValueError):
                validate_run_limits(duration, rate)


if __name__ == "__main__":
    unittest.main()
