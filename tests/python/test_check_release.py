import json
import sys
from pathlib import Path
from urllib.error import HTTPError

import pytest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "python"))
import check_release


class FakeResponse:
    status = 200

    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False


def test_run_writes_reports_and_returns_success(tmp_path, monkeypatch):
    config = tmp_path / "services.json"
    config.write_text(json.dumps([{
        "name": "demo", "url": "https://unit.test", "expectedStatus": 200,
        "timeoutSeconds": 2
    }]))
    monkeypatch.setattr(check_release, "urlopen", lambda *args, **kwargs: FakeResponse())
    results, code = check_release.run_check(config, tmp_path / "reports")
    assert code == 0
    assert results[0].passed
    assert (tmp_path / "reports" / "report.json").exists()
    assert (tmp_path / "reports" / "report.csv").exists()
    assert (tmp_path / "logs" / "release-check.log").exists()


def test_http_error_is_recorded_as_failure(tmp_path, monkeypatch):
    config = tmp_path / "services.json"
    config.write_text(json.dumps([{
        "name": "broken", "url": "https://unit.test", "expectedStatus": 200
    }]))

    def http_500(*args, **kwargs):
        raise HTTPError("https://unit.test", 500, "Server Error", {}, None)

    monkeypatch.setattr(check_release, "urlopen", http_500)
    results, code = check_release.run_check(config, tmp_path / "reports")
    assert code == 1
    assert results[0].actual_status == 500
    assert not results[0].passed


def test_missing_config_does_not_crash(tmp_path):
    results, code = check_release.run_check(tmp_path / "missing.json", tmp_path / "reports")
    assert code == 1
    assert "Configuration error" in results[0].error


def test_missing_service_name_reports_field_and_entry_number(tmp_path):
    config = tmp_path / "services.json"
    config.write_text(json.dumps([{"url": "https://unit.test"}]))

    services, error = check_release.load_services(config)

    assert services == []
    assert error == "Configuration error: Service #1 is missing required field 'name'"


def test_missing_optional_values_use_shared_defaults(tmp_path):
    config = tmp_path / "services.json"
    config.write_text(json.dumps([{"name": "minimal", "url": "https://unit.test"}]))

    services, error = check_release.load_services(config)

    assert error is None
    assert services[0].expectedStatus == 200
    assert services[0].timeoutSeconds == 5


@pytest.mark.parametrize(
    ("field", "value"),
    [
        ("name", None),
        ("name", "   "),
        ("url", None),
        ("url", ""),
    ],
)
def test_null_or_blank_required_fields_are_rejected(tmp_path, field, value):
    config = tmp_path / "services.json"
    entry = {"name": "demo", "url": "https://unit.test"}
    entry[field] = value
    config.write_text(json.dumps([entry]))

    services, error = check_release.load_services(config)

    assert services == []
    assert error == f"Configuration error: Service #1 is missing required field '{field}'"


def test_all_entries_are_validated_before_any_request(tmp_path, monkeypatch):
    config = tmp_path / "services.json"
    config.write_text(json.dumps([
        {"name": "valid-first", "url": "https://unit.test"},
        {"name": "blank-name", "url": "https://unit.test", "name": "   "},
    ]))
    requested = False

    def unexpected_request(*args, **kwargs):
        nonlocal requested
        requested = True
        raise AssertionError("No request should run for invalid configuration.")

    monkeypatch.setattr(check_release, "urlopen", unexpected_request)
    results, code = check_release.run_check(config, tmp_path / "reports")

    assert code == 1
    assert not requested
    assert "Service #2 is missing required field 'name'" in results[0].error
