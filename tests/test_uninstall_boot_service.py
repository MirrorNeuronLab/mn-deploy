"""The uninstaller removes the Linux boot service only after a start in progress."""

import hashlib
from pathlib import Path
import subprocess

import pytest

SCRIPT = Path(__file__).resolve().parents[1] / "uninstall.sh"
START = "start --job-mode=fail"


def remove_service(tmp_path, *, container=True, job="", show=0, start=0, link=False):
    """Run the boot service step of the script with fake commands."""
    home = (tmp_path / "runtime home").resolve()
    tools = tmp_path / "tools"
    for directory in (home / "bin", home / "venv/bin", tools):
        directory.mkdir(parents=True)
    fakes = {
        tools / "uname": "echo Linux",
        tools / "systemctl": f"""echo "systemctl $*" >> "$CALLS"
case "$*" in
  *show*) echo "{job}"; exit {show} ;;
  *start*) exit {start} ;;
esac""",
        home / "bin/mn-runtime": 'echo "remove $*" >> "$CALLS"',
        home / "venv/bin/python": '[ "$1" = -c ] || echo "remove $*" >> "$CALLS"',
    }
    for path, body in fakes.items():
        path.write_text(f"#!/bin/sh\n{body}\n")
        path.chmod(0o755)
    install = home
    if link:
        install = tmp_path / "link"
        install.symlink_to(home)

    source = SCRIPT.read_text()
    begin = source.index("# Cancelling a start leaves sandbox processes")
    step = source[begin : source.index("fi </dev/null\n", begin) + 14]
    calls = tmp_path / "calls"
    result = subprocess.run(
        ["bash", "-c", f'set -euo pipefail\nprint_step() {{ echo "==> $1"; }}\n{step}'],
        env={
            "PATH": f"{tools}:/usr/bin:/bin:/sbin",
            "CALLS": str(calls),
            "CONTAINER_SDK": "Y" if container else "N",
            "INSTALL_DIR": str(install),
            "RUNTIME_BIN_DIR": str(install / "bin"),
            "VENV_DIR": str(install / "venv"),
        },
        capture_output=True,
        text=True,
    )
    assert result.returncode == 0, result.stdout + result.stderr
    unit = hashlib.sha256(str(home).encode()).hexdigest()[:16]
    log = calls.read_text().splitlines()
    assert f"mirror-neuron-runtime-{unit}.service" in log[0]
    return f"mirror-neuron-runtime-{unit}.service", log, result.stdout


@pytest.mark.parametrize("container", [True, False])
@pytest.mark.parametrize("start", [0, 1])
@pytest.mark.parametrize("link", [True, False])
def test_a_start_in_progress_finishes_first(tmp_path, container, start, link):
    unit, log, output = remove_service(
        tmp_path, container=container, job="42", start=start, link=link
    )
    assert log[1] == f"systemctl --user {START} {unit}"
    assert log[2].startswith("remove ")
    assert len(log) == 3
    assert "==> Waiting for the runtime to finish starting" in output


@pytest.mark.parametrize("container", [True, False])
@pytest.mark.parametrize("show", [0, 1])
def test_nothing_is_started_without_a_pending_start(tmp_path, container, show):
    _, log, output = remove_service(tmp_path, container=container, show=show)
    assert log[1].startswith("remove ")
    assert len(log) == 2
    assert "Waiting" not in output
