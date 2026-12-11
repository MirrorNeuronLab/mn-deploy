"""Source SDK installs resolve third-party dependencies outside the GAR catalog."""

import json
import os
from pathlib import Path
import subprocess
import sys

import pytest


INSTALLER = Path(__file__).resolve().parents[1] / "install_dev.sh"


@pytest.mark.parametrize(
    "overrides,expected",
    [
        ({}, "https://pypi.org/simple"),
        (
            {"MN_PYTHON_EXTRA_INDEX_URL": "https://legacy.example/simple"},
            "https://legacy.example/simple",
        ),
        (
            {"MN_PIP_EXTRA_INDEX_URL": "https://custom.example/simple"},
            "https://custom.example/simple",
        ),
        (
            {
                "MN_PIP_EXTRA_INDEX_URL": "https://custom.example/simple",
                "MN_PYTHON_EXTRA_INDEX_URL": "https://legacy.example/simple",
            },
            "https://custom.example/simple",
        ),
    ],
)
def test_source_sdk_install_uses_dependency_index(tmp_path, overrides, expected):
    venv = tmp_path / "venv"
    binary = venv / "bin"
    binary.mkdir(parents=True)
    calls = tmp_path / "calls.jsonl"
    python = binary / "python"
    python.write_text(
        f"#!{sys.executable}\n"
        "import json, os, sys\n"
        "with open(os.environ['PIP_CALLS'], 'a') as log:\n"
        "    log.write(json.dumps(sys.argv[1:]) + '\\n')\n"
    )
    python.chmod(0o755)
    for name in ("mn-sdk", "mn-runtime"):
        executable = binary / name
        executable.write_text("#!/bin/sh\nexit 0\n")
        executable.chmod(0o755)
    motifs = tmp_path / "motifs"
    motifs.mkdir()
    (motifs / "index.json").write_text("{}")
    for part in ("graphs", "components", "commands", "agents"):
        (motifs / part).mkdir()
    wheel = tmp_path / "mn_sdk-0.1.1-py3-none-any.whl"
    wheel.touch()
    environment = {
        key: value
        for key, value in os.environ.items()
        if key not in {"MN_PIP_EXTRA_INDEX_URL", "MN_PYTHON_EXTRA_INDEX_URL"}
    }
    environment.update(overrides, PIP_CALLS=str(calls))
    result = subprocess.run(
        [
            "bash",
            "-c",
            'source "$1"; VENV_DIR="$2"; mn_install_sdk_environment "$3" "$4" "" Y',
            "test-sdk",
            str(INSTALLER),
            str(venv),
            str(wheel),
            str(motifs),
        ],
        env=environment,
        text=True,
        capture_output=True,
        check=False,
    )
    assert result.returncode == 0, result.stdout + result.stderr
    commands = [json.loads(line) for line in calls.read_text().splitlines()]
    install = next(
        command for command in commands if command[:3] == ["-m", "pip", "install"]
    )
    assert install[install.index("--extra-index-url") + 1] == expected
    assert install[-1] == f"{wheel}[source-providers,context]"
    assert (venv / "share/mn-sdk/wheels/worker-wheel").read_text().strip() == wheel.name


@pytest.mark.parametrize("custom_cargo_home", [False, True])
def test_sdk_build_finds_cargo_outside_the_callers_path(tmp_path, custom_cargo_home):
    checkout = tmp_path / "mn-sdk"
    checkout.mkdir()
    (checkout / "Cargo.toml").touch()
    cargo_home = tmp_path / ("cargo home" if custom_cargo_home else ".cargo")
    cargo = cargo_home / "bin/cargo"
    cargo.parent.mkdir(parents=True)
    cargo.write_text('#!/bin/sh\nprintf "%s\\n" "$*" > "$CARGO_CALLS"\nexit 17\n')
    cargo.chmod(0o755)
    calls = tmp_path / "cargo-calls"
    environment = {
        "HOME": str(tmp_path),
        "PATH": "/usr/bin:/bin",
        "CARGO_CALLS": str(calls),
    }
    if custom_cargo_home:
        environment["CARGO_HOME"] = str(cargo_home)
    result = subprocess.run(
        [
            "bash",
            "-c",
            'source "$1"; mn_install_sdk "$2" "" "" Y',
            "test-sdk",
            str(INSTALLER),
            str(checkout),
        ],
        env=environment,
        text=True,
        capture_output=True,
        check=False,
    )
    # Stop at the compiler boundary; no runtime or package installation occurs.
    assert result.returncode != 0
    assert calls.is_file(), result.stdout + result.stderr
    assert calls.read_text().startswith("build --locked --release ")
