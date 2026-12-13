"""Runtime reinstall cleanup must preserve job-owned workers and argument boundaries."""

import os
from pathlib import Path
import re
import subprocess

import pytest


@pytest.mark.parametrize("cleanup_status", [0, 23])
def test_binary_activation_reconciles_before_stopping_the_old_runtime(
    tmp_path, cleanup_status
):
    home = tmp_path / "runtime home"
    binary = home / "venv/bin"
    binary.mkdir(parents=True)
    client = home / "bin/mn"
    client.parent.mkdir()
    log = tmp_path / "calls"
    client.write_text(
        '#!/bin/sh\n[ -f "$MN_HOME/venv/old" ] || exit 99\n'
        'printf "%s\\n" "$*" >> "$CALLS"\n'
        f"exit {cleanup_status}\n"
    )
    client.chmod(0o755)
    runtime = binary / "mn-runtime"
    runtime.write_text('#!/bin/sh\nprintf "%s\\n" "$1" >> "$CALLS"\n')
    runtime.chmod(0o755)
    (home / "venv/old").touch()
    backup = tmp_path / "rollback"
    backup.mkdir()
    script = r"""
set -eu
source "$1"
INSTALL_DIR="$2" VENV_DIR="$2/venv" BIN_DIR="$2/bin" MN_HOME="$2"
export MN_HOME
MN_BINARY_BACKUP="$3"
mn_stop_runtime_containers_for_reinstall() { echo containers >> "$CALLS"; }
mn_binary_activate_install
"""
    result = subprocess.run(
        [
            "bash",
            "-c",
            script,
            "test",
            str(Path(__file__).resolve().parents[1] / "install.sh"),
            str(home),
            str(backup),
        ],
        env={**os.environ, "CALLS": str(log)},
        capture_output=True,
        text=True,
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert log.read_text().splitlines() == [
        "runtime cleanup --yes",
        "status",
        "stop",
        "containers",
    ]
    assert (backup / "venv/old").exists()
    assert ("preserving resources and cleanup evidence" in result.stdout) is (
        cleanup_status != 0
    )


@pytest.mark.parametrize("inventory", ["", "worker", "core\nworker\napi"])
def test_reinstall_removes_only_runtime_containers(tmp_path, inventory):
    source = Path(__file__).resolve().parents[1].joinpath("install.sh").read_text()
    function = re.search(
        r"^function mn_stop_runtime_containers_for_reinstall\(\) \{\n.*?^\}",
        source,
        re.M | re.S,
    ).group()
    harness = r"""
set -euo pipefail
print_detail() { :; }
print_step() { :; }
print_error() { printf '%s\n' "$1" >&2; }
podman() {
    case "$1" in
        ps) printf '%s\n' "$INVENTORY" ;;
        inspect)
            if [ "$4" = worker ]; then printf '%s\n' docker_worker; fi
            ;;
        rm)
            shift 2
            printf '%s\n' "$@" > "$REMOVED"
            ;;
        *) return 99 ;;
    esac
}
"""
    result = subprocess.run(
        [
            "/bin/bash",
            "-c",
            harness + function + "\nmn_stop_runtime_containers_for_reinstall\n",
        ],
        env={
            **os.environ,
            "INVENTORY": inventory,
            "REMOVED": str(tmp_path / "removed"),
        },
        text=True,
        capture_output=True,
    )
    assert result.returncode == 0, result.stderr
    removed = tmp_path / "removed"
    if inventory == "core\nworker\napi":
        assert removed.read_text().splitlines() == ["core", "api"]
    else:
        assert not removed.exists()
