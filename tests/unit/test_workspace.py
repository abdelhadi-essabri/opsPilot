"""Smoke tests: every uv workspace package must be installed and importable."""

import importlib

import pytest

PACKAGES = [
    "opspilot_common",
    "opspilot_ingestion",
    "opspilot_ml",
    "opspilot_agent",
]


@pytest.mark.parametrize("package", PACKAGES)
def test_package_is_importable(package: str) -> None:
    module = importlib.import_module(package)
    assert module.__name__ == package
