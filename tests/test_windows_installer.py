"""Checks of the Windows installer that need no PowerShell. See tests/windows too."""

from pathlib import Path
import os
import re
import subprocess

import pytest

ROOT = Path(__file__).resolve().parents[1]
INSTALL = (ROOT / "install.ps1").read_text()
UNINSTALL = (ROOT / "uninstall.ps1").read_text()
BASH = (ROOT / "install.sh").read_text()


@pytest.mark.parametrize("name", ["install.ps1", "uninstall.ps1"])
def test_windows_powershell_can_run_the_download(name):
    # Version 5.1 decodes the script as ANSI text, and `exit` under `iex` closes
    # the terminal. Only the elevated child process may exit.
    data = (ROOT / name).read_bytes()
    assert data.isascii()
    statements = [
        line
        for line in data.decode().splitlines()
        if re.match(r"\s*(?:[^#'\"]*[;{]\s*)?exit\b", line)
    ]
    assert not statements


def test_release_versions_come_from_install_sh():
    names = re.findall(r"Get-InstallerPin \$InstallScript '(\w+)'", INSTALL)
    assert len(names) == 3
    for name in names:
        # The pattern that Get-InstallerPin builds.
        assert re.search(
            rf'^{name}="\$\{{{name}:-(v\d+\.\d+\.\d+)\}}"\r?$', BASH, re.M
        ), name
    assert not re.search(r"['\"]v\d+\.\d+\.\d+['\"]", INSTALL)


def test_both_installers_use_the_same_wasmtime():
    windows = re.search(r"\$WasmtimeVersion = '([\d.]+)'", INSTALL).group(1)
    assert f"version={windows}\n" in BASH
    digests = re.findall(r"^\s+(?:x86_64|aarch64)\s+= '([0-9a-f]{64})'$", INSTALL, re.M)
    assert len(set(digests)) == 2


def test_setup_uses_the_documented_commands():
    for command in (
        "wsl.exe --update; wsl.exe --install --no-distribution",
        "winget.exe install -e --id $PodmanPackage",
        "$PodmanPackage = 'RedHat.Podman'",
        "$LlamaCommand = 'irm https://llama.app/install.ps1 | iex'",
    ):
        assert command in INSTALL
    assert "Podman Desktop" not in INSTALL


@pytest.mark.parametrize("mode, repaired", [(0o755, False), (0o555, True)])
def test_runtime_can_add_its_service_to_the_podman_machine(tmp_path, mode, repaired):
    # Podman creates this folder as root in its WSL2 machine.
    start = INSTALL.index("$prepare = ")
    block = INSTALL[start : INSTALL.index("if ((Invoke-Machine", start)]
    lines = [line for line in block.splitlines() if not line.strip().startswith("#")]
    command = "".join(re.findall(r"'(.*)'", "\n".join(lines)))
    assert '"' not in command
    units = tmp_path / ".config/systemd/user"
    units.mkdir(parents=True)
    units.chmod(mode)
    sudo = tmp_path / "bin/sudo"
    sudo.parent.mkdir()
    sudo.write_text('#!/bin/sh\necho "$@" >> "$HOME/sudo.log"\n')
    sudo.chmod(0o755)
    environment = {"HOME": str(tmp_path), "PATH": f"{sudo.parent}:{os.environ['PATH']}"}
    subprocess.run(["bash", "-c", command], env=environment, check=True)
    log = tmp_path / "sudo.log"
    calls = log.read_text() if log.exists() else ""
    assert (f"chown -R {os.getuid()}:{os.getgid()} {units.parent}" in calls) == repaired


def test_client_mode_skips_the_runtime_setup():
    entry = INSTALL[INSTALL.index("function Install-MirrorNeuron") :]
    calls = ("Initialize-Wsl", "Install-Podman", "Start-PodmanMachine")
    guard = entry.index("if ($runtime) {")
    assert all(guard < entry.index(name) < entry.index("$scriptPath") for name in calls)
    guard = entry.index("if ($runtime) {", guard + 1)
    assert guard < entry.index("Install-Llama") < entry.index("Install-Runtime")


def test_the_scripts_never_touch_the_runtime_credential():
    # The launcher reads it once to save the connection.
    assert "runtime.token" not in INSTALL + UNINSTALL


def test_removal_keeps_shared_software():
    commands = [line for line in UNINSTALL.splitlines() if "Write-Host" not in line]
    assert not re.search(r"machine'?,? '?rm|winget|--unregister", "\n".join(commands))
