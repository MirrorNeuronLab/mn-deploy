"""Check how the installers report an unusable host sandbox on Linux."""

import os
import shutil
import subprocess
from pathlib import Path

import pytest

DEPLOY = Path(__file__).resolve().parents[1]


@pytest.fixture
def check(tmp_path):
    def run(
        tools=("bwrap", "socat", "rg"), host="Linux", works=True, script="install.sh"
    ):
        bin_dir = tmp_path / "bin"
        shutil.rmtree(bin_dir, ignore_errors=True)
        bin_dir.mkdir()
        for name in tools:
            code = 0 if works else 1
            (bin_dir / name).write_text(f"#!/bin/sh\nexit {code}\n")
            (bin_dir / name).chmod(0o755)
        result = subprocess.run(
            [
                "bash",
                "-c",
                'source "$1"; set -eu; uname() { echo "$HOST_OS"; }\n'
                "mn_prepare_runtime_podman() { :; }; mn_prepare_podman_gpus() { :; }\n"
                'PATH="$FAKES"; mn_begin_runtime_install; echo continued',
                "test",
                str(DEPLOY / script),
            ],
            env={**os.environ, "FAKES": str(bin_dir), "HOST_OS": host},
            capture_output=True,
            text=True,
            timeout=30,
        )
        # The check never stops an install.
        assert result.returncode == 0, result.stdout + result.stderr
        assert "continued" in result.stdout
        return result.stdout

    return run


@pytest.mark.parametrize("script", ["install.sh", "install_dev.sh"])
def test_missing_commands_are_named(check, script):
    out = check(tools=("socat",), script=script)
    assert "need these commands: bwrap rg." in out and "README" in out


def test_a_refused_namespace_is_reported(check):
    out = check(works=False)
    assert "user namespaces" in out and "README" in out


@pytest.mark.parametrize("options", [{}, {"host": "Darwin", "tools": ()}])
def test_a_ready_or_different_computer_gets_no_warning(check, options):
    assert "Next:" not in check(**options)
