"""Keep the current runtime free of client containers."""

from pathlib import Path

import yaml


def test_current_compose_omits_native_web_ui():
    current = Path(__file__).resolve().parents[1] / "docker-compose.yml"
    document = yaml.safe_load(current.read_text())
    assert "web-ui" not in document["services"]
    assert "web-ui-npm-cache" not in document["volumes"]
