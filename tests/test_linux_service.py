"""Settings and rollback of the systemd user service that starts the runtime."""

import hashlib
import subprocess
from pathlib import Path

import pytest

DEPLOY = Path(__file__).resolve().parents[1]


def port_settings(tmp_path, saved="", **environment):
    config = tmp_path / "docker-compose.env"
    config.write_text(saved)
    result = subprocess.run(
        [
            "bash",
            "-c",
            'source "$1"; mn_runtime_port_settings "$2"',
            "test",
            str(DEPLOY / "install.sh"),
            str(config),
        ],
        env={"PATH": "/usr/bin:/bin", "HOME": str(tmp_path), **environment},
        capture_output=True,
        text=True,
    )
    assert result.returncode == 0, result.stderr
    return dict(line.split("=", 1) for line in result.stdout.splitlines())


def test_context_and_artifact_ports_reach_the_file_the_service_reads(tmp_path):
    keys = ("MN_CONTEXT_HOST_PORT", "MN_ARTIFACT_PORT")

    def ports(*args, **environment):
        settings = port_settings(tmp_path, *args, **environment)
        return [settings[key] for key in keys]

    assert ports() == ["50052", "55660"]
    assert ports(MN_CONTEXT_HOST_PORT="50152", MN_ARTIFACT_PORT="55760") == [
        "50152",
        "55760",
    ]
    # A reinstall without the variables keeps the ports, and a new value wins.
    saved = "MN_CONTEXT_HOST_PORT=50152\nMN_ARTIFACT_PORT=55760\n"
    assert ports(saved) == ["50152", "55760"]
    assert ports(saved, MN_ARTIFACT_PORT="55860") == ["50152", "55860"]


# The fake runtime writes the unit as `boot-service --start` does, then cannot start.
INSTALL = """source "$1"
INSTALL_DIR="$2" VENV_DIR="$2/venv" INSTALL_METADATA_FILE="$2/install_metadata.json"
BIN_DIR="$2/bin"
mn_reset_release_lock() { :; }
mn_reconcile_native_resources_before_reinstall() { :; }
mn_stop_runtime_containers_for_reinstall() { :; }
podman() { :; }
mn_binary_begin_install
mn_binary_activate_install
mkdir -p "$VENV_DIR" "$BIN_DIR"
printf '#!/bin/sh\\n' > "$BIN_DIR/mn-runtime-host"
cat > "$BIN_DIR/mn-runtime" <<'RUNTIME'
#!/bin/sh
echo "new runtime $*" >> "$CALLS"
[ "$1" = boot-service ] || exit 0
mkdir -p "$(dirname "$UNIT")"
echo new > "$UNIT"
exit 1
RUNTIME
chmod +x "$BIN_DIR/mn-runtime" "$BIN_DIR/mn-runtime-host"
[ "$3" = before-service ] || mn_start_boot_service
exit 17
"""


def failed_install(tmp_path, *, runtime, unit, stage="service", systemctl="exit 0"):
    home = tmp_path / "runtime home"
    (home / "bin").mkdir(parents=True)
    home = home.resolve()
    name = hashlib.sha256(str(home).encode()).hexdigest()[:16]
    path = tmp_path / f"config/systemd/user/mirror-neuron-runtime-{name}.service"
    if unit:
        path.parent.mkdir(parents=True)
        path.write_text("old\n")
    if runtime:
        for item in ("mn-runtime", "mn-runtime-host"):
            (home / "bin" / item).write_text("#!/bin/sh\nexit 0\n")
            (home / "bin" / item).chmod(0o755)
        (home / "venv").mkdir()
    tools = tmp_path / "tools"
    tools.mkdir()
    calls = tmp_path / "calls"
    (tools / "systemctl").write_text(
        f'#!/bin/sh\necho "systemctl $*" >> "$CALLS"\n{systemctl}\n'
    )
    (tools / "systemctl").chmod(0o755)
    result = subprocess.run(
        ["bash", "-c", INSTALL, "test", str(DEPLOY / "install.sh"), str(home), stage],
        env={
            "PATH": f"{tools}:/usr/bin:/bin",
            "HOME": str(tmp_path),
            "TMPDIR": str(tmp_path),
            "XDG_CONFIG_HOME": str(tmp_path / "config"),
            "CALLS": str(calls),
            "UNIT": str(path),
        },
        capture_output=True,
        text=True,
    )
    assert result.returncode != 0
    assert not list(home.glob(".release-install.*")), result.stdout + result.stderr
    assert (home / "bin/mn-runtime").exists() == runtime
    log = calls.read_text().splitlines() if calls.exists() else []
    return path, log, result


@pytest.mark.parametrize(
    "runtime,unit",
    [
        (False, False),  # First install.
        (True, False),  # The replaced runtime did not start at boot.
        (False, True),  # An earlier failed install left its unit behind.
    ],
)
def test_failed_install_removes_the_service_it_created(tmp_path, runtime, unit):
    path, log, _ = failed_install(tmp_path, runtime=runtime, unit=unit)
    assert not path.exists()
    stop = log.index(f"systemctl --user disable --now {path.name}")
    # systemd restarts the unit every 10 seconds, so disable it before stopping.
    assert stop < log.index("new runtime stop")
    assert log.index("systemctl --user daemon-reload") > stop


def test_failed_upgrade_keeps_the_service_of_the_restored_runtime(tmp_path):
    path, log, _ = failed_install(tmp_path, runtime=True, unit=True)
    assert path.exists()
    assert not any("disable" in line for line in log)


def test_failure_before_the_service_starts_leaves_systemd_alone(tmp_path):
    path, log, _ = failed_install(
        tmp_path, runtime=False, unit=True, stage="before-service"
    )
    assert path.read_text() == "old\n"
    assert not any(line.startswith("systemctl") for line in log)


def test_unremovable_service_is_reported_and_files_are_still_restored(tmp_path):
    path, _, result = failed_install(
        tmp_path, runtime=False, unit=False, systemctl="exit 1"
    )
    assert f"systemctl --user disable --now {path.name}" in result.stdout
