"""Checks of the Windows installer that need no PowerShell. See tests/windows too."""

from pathlib import Path
import os
import re
import subprocess
import tomllib

import pytest

ROOT = Path(__file__).resolve().parents[1]
INSTALL = (ROOT / "install.ps1").read_text()
UNINSTALL = (ROOT / "uninstall.ps1").read_text()
BASH = (ROOT / "install.sh").read_text()
ALL_LIMITS = "[cpuset cpu io memory pids]"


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


def prepare_machine(home, controllers, networking="nat"):
    """Run the setup of the Podman machine with fake tools, and return calls and output."""
    start = INSTALL.index("$prepare = ")
    block = INSTALL[start : INSTALL.index("if ((Invoke-Machine", start)]
    lines = [line for line in block.splitlines() if not line.strip().startswith("#")]
    command = "".join(re.findall(r"'(.*)'", "\n".join(lines)))
    # Windows PowerShell drops double quotes from arguments.
    assert '"' not in command
    tools = home / "bin"
    tools.mkdir(exist_ok=True)
    answers = {
        "sudo": "",
        "systemctl": "",
        "podman": controllers,
        "wslinfo": networking,
    }
    for name, answer in answers.items():
        tool = tools / name
        tool.write_text(
            f'#!/bin/sh\necho "{name} $@" >> "$HOME/calls.log"\necho "{answer}"\n'
        )
        tool.chmod(0o755)
    log = home / "calls.log"
    log.write_text("")
    environment = {"HOME": str(home), "PATH": f"{tools}:{os.environ['PATH']}"}
    result = subprocess.run(
        ["bash", "-c", command],
        env=environment,
        check=True,
        capture_output=True,
        text=True,
    )
    return log.read_text() + result.stdout


@pytest.mark.parametrize("mode, repaired", [(0o755, False), (0o555, True)])
def test_runtime_can_add_its_service_to_the_podman_machine(tmp_path, mode, repaired):
    # Podman creates this folder as root in its WSL2 machine.
    units = tmp_path / ".config/systemd/user"
    units.mkdir(parents=True)
    units.chmod(mode)
    calls = prepare_machine(tmp_path, ALL_LIMITS)
    assert (f"chown -R {os.getuid()}:{os.getgid()} {units.parent}" in calls) == repaired


def test_containers_start_where_wsl_supports_no_limits(tmp_path):
    settings = tmp_path / ".config/containers/containers.conf.d"
    conf = settings / "90-mirror-neuron-cgroups.conf"
    restart = "systemctl --user try-restart podman.service"
    prepare_machine(tmp_path, ALL_LIMITS)

    assert restart not in prepare_machine(tmp_path, ALL_LIMITS)
    assert not conf.exists()

    assert restart in prepare_machine(tmp_path, "[]")
    assert tomllib.loads(conf.read_text()) == {"containers": {"cgroups": "disabled"}}
    assert restart not in prepare_machine(tmp_path, "[]")

    # A later WSL release or setting brings the limits back.
    assert restart in prepare_machine(tmp_path, ALL_LIMITS)
    assert not conf.exists()


def test_containers_ignore_the_dns_search_domains_of_windows(tmp_path):
    conf = tmp_path / ".config/containers/containers.conf.d/90-mirror-neuron-dns.conf"
    restart = "systemctl --user try-restart podman.service"

    assert restart in prepare_machine(tmp_path, ALL_LIMITS)
    # Podman reads a single dot as no search domain.
    assert tomllib.loads(conf.read_text()) == {"containers": {"dns_searches": ["."]}}
    assert restart not in prepare_machine(tmp_path, ALL_LIMITS)


def test_setup_warns_that_mirrored_networking_blocks_docker_workers(tmp_path):
    warning = "cannot run while WSL uses networkingMode=mirrored"
    assert warning in prepare_machine(tmp_path, ALL_LIMITS, "mirrored")
    assert warning not in prepare_machine(tmp_path, ALL_LIMITS, "nat")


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


def test_a_new_install_accepts_only_what_removal_misses():
    # Older clients left these. Both scripts must agree on the exact name.
    pattern = r"\$ClientTempFile = '(.+)'"
    names = [re.findall(pattern, script) for script in (INSTALL, UNINSTALL)]
    assert names[0] == names[1] == [r"^\.tmp[A-Za-z0-9]{6}$"]
    remove = UNINSTALL[UNINSTALL.index("function Remove-Client") :]
    assert remove.index("$ClientTempFile") < remove.index("Remove-UserPath $bin")


def test_both_scripts_recover_the_podman_machine_alike():
    # Each script is downloaded alone, so both carry these functions.
    for name in ("Test-BlockedPort", "Open-PodmanMachine"):
        bodies = [
            re.search(
                rf"^    function {name}\(.*?^    }}$", script, re.M | re.S
            ).group()
            for script in (INSTALL, UNINSTALL)
        ]
        assert bodies[0] == bodies[1]
    # Nothing else may start the machine, or it would skip the recovery.
    for script in (INSTALL, UNINSTALL):
        body = script[script.index("function Open-PodmanMachine") :]
        body = body[: body.index("\n    }\n")]
        assert script.count("& $Podman machine start") == 2
        assert body.count("& $Podman machine start") == 2


def test_both_scripts_show_and_restore_the_output_of_wsl():
    for script in (INSTALL, UNINSTALL):
        start = script.index("[Console]::OutputEncoding = New-Object Text.UTF8Encoding")
        assert start < script.index("[Console]::OutputEncoding = $encoding")
