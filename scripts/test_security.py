#!/usr/bin/env python3
"""Security regression suite for io.github.layolayo.omantigravity."""

import json
import os
from pathlib import Path
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from check_latency import MAX_LOG_READ_BYTES, get_latency_report, read_log_tail, validate_host
from read_usage import MAX_LIMITS, MAX_MODELS, MAX_USAGE_BYTES, read_bounded_usage
from secure_fs import open_verified_chain, run_sandboxed_binary_fd


def test_ssrf_host_validation():
    assert validate_host("daily-cloudcode-pa.googleapis.com") is True
    for bad in [
        "127.0.0.1", "169.254.169.254", "::1", "localhost",
        "foo.local", "bar.internal", "-bad.com", "a@b.com", "https://example.com"
    ]:
        assert validate_host(bad) is False, f"Failed to reject {bad}"


def test_verified_binary_fd():
    ping_fd = open_verified_chain(Path("/usr/bin/ping"), want_dir=False, require_root=True)
    assert ping_fd is not None
    try:
        out = run_sandboxed_binary_fd(ping_fd, ["-V"], timeout=2.0)
        assert out is not None and "ping" in out.lower()
    finally:
        os.close(ping_fd)


def test_symlink_and_fifo_resistance():
    cache_root = Path.home() / ".cache"
    cache_root.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=cache_root) as tmp:
        d = Path(tmp)
        fifo = d / "cli-fifo.log"
        os.mkfifo(fifo)
        secret = d / "secret.txt"
        secret.write_text("SECRET", encoding="utf-8")
        sym = d / "cli-sym.log"
        os.symlink(secret, sym)

        dir_fd = open_verified_chain(d, want_dir=True, require_root=False)
        assert dir_fd is not None
        try:
            assert read_log_tail(dir_fd, "cli-fifo.log") is None
            assert read_log_tail(dir_fd, "cli-sym.log") is None
        finally:
            os.close(dir_fd)


def test_bounded_log_tail():
    cache_root = Path.home() / ".cache"
    cache_root.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=cache_root) as tmp:
        d = Path(tmp)
        big = d / "cli-big.log"
        with open(big, "wb") as f:
            f.write(b"A" * (MAX_LOG_READ_BYTES + 4096) + b"\nFINAL_LINE\n")

        dir_fd = open_verified_chain(d, want_dir=True, require_root=False)
        assert dir_fd is not None
        try:
            text = read_log_tail(dir_fd, "cli-big.log")
            assert text is not None
            assert len(text.encode("utf-8")) <= MAX_LOG_READ_BYTES
            assert "FINAL_LINE" in text
        finally:
            os.close(dir_fd)


def test_latency_report_no_network_by_default():
    with tempfile.TemporaryDirectory() as tmp:
        rep = get_latency_report(log_dir=Path(tmp), enable_network=False)
        assert rep["status"] == "ok"
        assert rep["network"]["ping_ms"] is None
        assert rep["network"]["ttfb_ms"] is None


def test_bounded_usage_reader():
    cache_root = Path.home() / ".cache"
    cache_root.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=cache_root) as tmp:
        d = Path(tmp)

        # 1. Reject oversized usage file (> 256 KiB)
        big = d / "agy.json"
        big.write_bytes(b" " * (MAX_USAGE_BYTES + 1024))
        assert read_bounded_usage(usage_dir=d) is None

        # 2. Reject malformed JSON
        big.write_text("{not valid json", encoding="utf-8")
        assert read_bounded_usage(usage_dir=d) is None

        # 3. Reject symlink and FIFO
        big.unlink()
        secret = d / "secret.json"
        secret.write_text('{"ready": true}', encoding="utf-8")
        os.symlink(secret, big)
        assert read_bounded_usage(usage_dir=d) is None
        big.unlink()
        os.mkfifo(big)
        assert read_bounded_usage(usage_dir=d) is None
        big.unlink()

        # 4. Enforce collection caps on limits and todayTokensByModel
        payload = {
            "ready": True,
            "limits": [{"title": f"Win {i}", "label": f"Window {i}", "percent": 0.1} for i in range(40)],
            "todayTokensByModel": {f"model-{i}": i * 100 for i in range(120)},
            "todayPrompts": 12,
            "todaySessions": 3,
            "todayTotalTokens": 50000,
        }
        big.write_text(json.dumps(payload), encoding="utf-8")
        res = read_bounded_usage(usage_dir=d)
        assert res is not None
        assert len(res["limits"]) == MAX_LIMITS
        assert len(res["todayTokensByModel"]) == MAX_MODELS
        assert res["todayPrompts"] == 12


if __name__ == "__main__":
    test_ssrf_host_validation()
    test_verified_binary_fd()
    test_symlink_and_fifo_resistance()
    test_bounded_log_tail()
    test_latency_report_no_network_by_default()
    test_bounded_usage_reader()
    print("All security tests passed.")
