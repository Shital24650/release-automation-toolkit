#!/usr/bin/env python3
"""Check configured service endpoints and write release-gate reports."""

from __future__ import annotations

import argparse
import csv
import json
import logging
import sys
import time
from dataclasses import asdict, dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Any
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen


@dataclass
class ServiceConfig:
    """One service that must be healthy before a release."""

    name: str
    url: str
    expectedStatus: int = 200
    timeoutSeconds: int = 5


@dataclass
class CheckResult:
    """The measured result for one configured service."""

    name: str
    url: str
    expected_status: int
    actual_status: int | None
    response_time_ms: float
    passed: bool
    error: str = ""


def load_services(config_path: Path) -> tuple[list[ServiceConfig], str | None]:
    """Read and validate the JSON configuration without raising to the caller."""
    try:
        raw: Any = json.loads(config_path.read_text(encoding="utf-8"))
        if not isinstance(raw, list):
            raise ValueError("The configuration must contain a JSON array.")
        services: list[ServiceConfig] = []
        for index, item in enumerate(raw, start=1):
            if not isinstance(item, dict):
                raise ValueError(f"Service #{index} must be a JSON object.")

            # Validate raw JSON values before converting them to strings.
            for field in ("name", "url"):
                value = item.get(field)
                if not isinstance(value, str) or not value.strip():
                    raise ValueError(f"Service #{index} is missing required field '{field}'")

            service = ServiceConfig(
                name=item["name"],
                url=item["url"],
                expectedStatus=int(item.get("expectedStatus", 200)),
                timeoutSeconds=int(item.get("timeoutSeconds", 5)),
            )
            if service.timeoutSeconds <= 0:
                raise ValueError(f"timeoutSeconds must be positive for {service.name}.")
            services.append(service)
        if not services:
            raise ValueError("The configuration contains no services.")
        return services, None
    except (OSError, json.JSONDecodeError, KeyError, TypeError, ValueError) as exc:
        return [], f"Configuration error: {exc}"


def check_service(service: ServiceConfig) -> CheckResult:
    """Call one URL and convert HTTP/network errors into a normal result row."""
    started = time.perf_counter()
    status: int | None = None
    error = ""
    try:
        request = Request(service.url, headers={"User-Agent": "release-health-check/1.0"})
        # HTTPError is also a response: record its status instead of losing it.
        with urlopen(request, timeout=service.timeoutSeconds) as response:
            status = response.status
    except HTTPError as exc:
        status = exc.code
    except (TimeoutError, URLError, OSError, ValueError) as exc:
        error = str(exc.reason if isinstance(exc, URLError) else exc)
    elapsed = round((time.perf_counter() - started) * 1000, 2)
    passed = status == service.expectedStatus and not error
    if status is not None and status != service.expectedStatus:
        error = f"Expected HTTP {service.expectedStatus}, received HTTP {status}."
    return CheckResult(
        service.name, service.url, service.expectedStatus, status, elapsed, passed, error
    )


def run_check(config_path: Path, output_dir: Path) -> tuple[list[CheckResult], int]:
    """Run all checks, save JSON/CSV reports and append an audit log line."""
    output_dir.mkdir(parents=True, exist_ok=True)
    log_dir = output_dir.parent / "logs" if output_dir.name == "reports" else output_dir / "logs"
    log_dir.mkdir(parents=True, exist_ok=True)
    # Use UTC for log timestamps so entries are consistent across machines.
    logging.Formatter.converter = time.gmtime
    logging.basicConfig(
        filename=log_dir / "release-check.log",
        level=logging.INFO,
        format="%(asctime)s UTC %(levelname)s %(message)s",
        force=True,
    )

    services, config_error = load_services(config_path)
    if config_error:
        results = [CheckResult("configuration", str(config_path), 0, None, 0.0, False, config_error)]
    else:
        results = [check_service(service) for service in services]

    timestamp = datetime.now(timezone.utc).isoformat()
    report = {
        "timestamp": timestamp,
        "passed": sum(result.passed for result in results),
        "failed": sum(not result.passed for result in results),
        "results": [asdict(result) for result in results],
    }
    (output_dir / "report.json").write_text(json.dumps(report, indent=2), encoding="utf-8")
    with (output_dir / "report.csv").open("w", newline="", encoding="utf-8") as handle:
        writer = csv.DictWriter(handle, fieldnames=list(asdict(results[0]).keys()))
        writer.writeheader()
        writer.writerows(asdict(result) for result in results)

    for result in results:
        logging.info("%s passed=%s status=%s response_ms=%.2f error=%s",
                     result.name, result.passed, result.actual_status,
                     result.response_time_ms, result.error)

    print(f"{'SERVICE':<22} {'EXPECTED':<10} {'ACTUAL':<10} {'TIME (ms)':<12} RESULT")
    print("-" * 72)
    for result in results:
        actual = str(result.actual_status) if result.actual_status is not None else "N/A"
        print(f"{result.name:<22} {result.expected_status:<10} {actual:<10} "
              f"{result.response_time_ms:<12.2f} {'PASS' if result.passed else 'FAIL'}")
        if result.error:
            print(f"  Detail: {result.error}")
    failed = sum(not result.passed for result in results)
    print(f"\nSummary: {len(results) - failed} passed, {failed} failed")
    print(f"Reports: {output_dir / 'report.json'} and {output_dir / 'report.csv'}")
    return results, 1 if failed else 0


def main() -> int:
    """Parse command-line options and return the release-gate exit code."""
    parser = argparse.ArgumentParser(description="Run a pre-release service health check.")
    parser.add_argument("--config", type=Path, default=Path("services.json"))
    parser.add_argument("--output-dir", type=Path, default=Path("reports"))
    args = parser.parse_args()
    _, exit_code = run_check(args.config, args.output_dir)
    return exit_code


if __name__ == "__main__":
    raise SystemExit(main())
