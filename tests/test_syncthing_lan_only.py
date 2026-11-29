"""Keep the managed Syncthing startup policy local, including on upgrades."""

from pathlib import Path

import yaml


def test_startup_applies_lan_only_policy_before_serving():
    compose = yaml.safe_load(
        (Path(__file__).parents[1] / "docker-compose.yml").read_text()
    )
    service = compose["services"]["syncthing"]
    startup, serve = service["entrypoint"][-1].split("exec /bin/entrypoint.sh", 1)
    assert "/bin/syncthing serve" in serve
    assert service["environment"]["MN_SYNCTHING_LAN_ONLY"] == "1"
    expected = {
        "relaysEnabled": "false",
        "globalAnnounceEnabled": "false",
        "natEnabled": "false",
        "localAnnounceEnabled": "true",
        "stunKeepaliveStartS": "0",
        "urAccepted": "-1",
        "autoUpgradeIntervalH": "0",
        "crashReportingEnabled": "false",
    }
    for tag, value in expected.items():
        assert f"s#<{tag}>[^<]*</{tag}>#<{tag}>{value}</{tag}>#" in startup
