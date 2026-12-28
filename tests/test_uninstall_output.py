"""Uninstaller output contracts using isolated client files and fake removal."""

from pathlib import Path
import shutil
import stat
import subprocess

import pytest

SCRIPT = Path(__file__).resolve().parents[1] / "uninstall.sh"
DIAGNOSTIC = "function cleanup_diagnostic() { echo raw-command-output; }"


@pytest.mark.parametrize("verbose", [False, True])
@pytest.mark.parametrize("status", [0, 37])
def test_cleanup_output_and_failure_status(tmp_path, verbose, status):
    home = tmp_path / "home"
    install = home / "client"
    install.mkdir(parents=True)
    (install / "install_metadata.json").write_text('{"install_role":"client"}')
    bins = tmp_path / "bin"
    bins.mkdir()
    for command in ("grep", "mktemp"):
        (bins / command).symlink_to(shutil.which(command))
    (bins / "bash").symlink_to("/bin/bash")
    # Installation removals are fake; only diagnostic logs are actually removed.
    # Simulate a child that prints code to both stdout and stderr.
    (bins / "rm").write_text(
        f"""#!/bin/bash
case "$*" in
  *mn-uninstall.*) exec /bin/rm "$@" ;;
esac
printf '%s\\n' "$*" >> "$TEST_CALLS"
printf '%s\\n' '{DIAGNOSTIC}'
printf '%s\\n' 'cleanup stderr diagnostic' >&2
exit {status}
"""
    )
    (bins / "rm").chmod(0o755)
    (bins / "rmdir").symlink_to(bins / "rm")
    result = subprocess.run(
        [str(SCRIPT), "--yes", "--no-runtime", *(["--verbose"] if verbose else [])],
        env={
            "HOME": str(home),
            "MN_HOME": str(install),
            "PATH": str(bins),
            "TMPDIR": str(tmp_path),
            "TEST_CALLS": str(tmp_path / "calls"),
            "NO_COLOR": "",
        },
        capture_output=True,
        text=True,
        timeout=5,
    )
    output = result.stdout + result.stderr
    assert result.returncode == status, output
    assert "==> Removing client packages" in output
    assert str(install / "venv") in (tmp_path / "calls").read_text()
    assert (DIAGNOSTIC in output) == verbose
    assert ("cleanup stderr diagnostic" in output) == verbose
    assert "\033" not in output
    if status:
        assert "error: Uninstallation failed during: Removing client packages" in output
        assert "MirrorNeuron client removed" not in output
        assert "Next:" in output
        if not verbose:
            log = next(tmp_path.glob("mn-uninstall.*"))
            assert str(log) in output
            assert DIAGNOSTIC in log.read_text()
            assert "cleanup stderr diagnostic" in log.read_text()
            assert stat.S_IMODE(log.stat().st_mode) == 0o600
    else:
        assert "✓ MirrorNeuron client removed." in output
        assert not list(tmp_path.glob("mn-uninstall.*"))


def test_inherited_tracing_does_not_dump_script(tmp_path):
    result = subprocess.run(
        [str(SCRIPT), "--help"],
        env={
            "PATH": "/usr/bin:/bin",
            "HOME": str(tmp_path),
            "SHELLOPTS": "verbose:xtrace",
        },
        capture_output=True,
        text=True,
        timeout=5,
    )
    output = result.stdout + result.stderr
    assert result.returncode == 0, output
    assert "Usage:" in output and "--verbose" in output
    assert "function print_header" not in output
    assert "+ exec" not in output
    assert not list(tmp_path.glob("mn-uninstall.*"))


def test_a_piped_uninstall_does_not_stop_early(tmp_path):
    # The documented `curl ... | bash`: every command shares its input with the script.
    home = tmp_path / "home"
    install = home / ".mn"
    install.mkdir(parents=True)
    bins = tmp_path / "bin"
    bins.mkdir()
    (bins / "uname").write_text("#!/bin/sh\necho Linux\n")
    # Answers nothing, and reads all of its input as Podman's remote client can.
    (bins / "podman").write_text(
        "#!/bin/sh\ncat >/dev/null\n"
        'case "$1 $2" in "network inspect" | "image inspect") exit 1 ;; esac\n'
    )
    for tool in bins.iterdir():
        tool.chmod(0o755)
    result = subprocess.run(
        ["bash", "-s", "--", "--yes"],
        input=SCRIPT.read_text(),
        env={
            "HOME": str(home),
            "PATH": f"{bins}:/usr/bin:/bin",
            "TMPDIR": str(tmp_path),
        },
        capture_output=True,
        text=True,
        timeout=30,
    )
    output = result.stdout + result.stderr
    assert result.returncode == 0, output
    assert "MirrorNeuron uninstallation completed." in output
    assert not install.exists()
