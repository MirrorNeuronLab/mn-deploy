"""Check how the installers make an NVIDIA GPU available to Podman."""

import os
import subprocess
from pathlib import Path

import pytest

DEPLOY = Path(__file__).resolve().parents[1]
FLAG = "no-additional-gids-for-device-nodes"
NAME = "NVIDIA_CTK_CDI_GENERATE_FEATURE_FLAGS"
FAKES = {
    # Like Podman 4: devices resolve only from a file without additionalGids.
    "podman": r"""#!/bin/bash
echo "podman $1" >> "$CALLS"
if [ "$1" = unshare ]; then exec /bin/rm -rf "${@: -1}"; fi
if [ ! -f "$SPEC" ] || grep -q additionalGids "$SPEC"; then
  echo "Error: setting up CDI devices: unresolvable CDI devices nvidia.com/gpu=all" >&2
else
  echo "Error: runc: exec: /mn-gpu-check: no such file or directory" >&2
fi
exit 127
""",
    # Like NVIDIA's service: write the file again with the last flags assigned.
    "systemctl": r"""#!/bin/bash
echo "systemctl $*" >> "$CALLS"
[ "$HAS_SERVICE" = yes ] || exit 1
[ "$1" = restart ] || exit 0
if [ -f "$ENV_FILE" ] && tail -n 1 "$ENV_FILE" | grep -q no-additional-gids; then
  echo "cdiVersion: 0.5.0" > "$SPEC"
fi
""",
    "sudo": r"""#!/bin/bash
echo "sudo $*" >> "$CALLS"
[ "$SUDO_WORKS" = yes ] || { echo "sudo: a password is required" >&2; exit 1; }
[ "$1" != -n ] || shift
exec "$@"
""",
}


@pytest.fixture
def check(tmp_path):
    bin_dir, gpus, temp = (tmp_path / name for name in ("bin", "gpus", "temp"))
    for folder in (bin_dir, gpus, temp):
        folder.mkdir()
    for name, text in FAKES.items():
        (bin_dir / name).write_text(text)
        (bin_dir / name).chmod(0o755)
    calls, spec, env_file = (tmp_path / n for n in ("calls", "nvidia.yaml", "cdi.env"))
    calls.touch()

    def run(script="install.sh", host="Linux", sudo="yes", service="yes", **env):
        result = subprocess.run(
            [
                "bash",
                "-c",
                'source "$1"; set -eu; uname() { echo "$HOST_OS"; }; id() { echo 1000; }\n'
                'MN_NVIDIA_GPUS_DIR="$GPUS" MN_NVIDIA_CDI_SPEC="$SPEC" MN_NVIDIA_CDI_ENV="$ENV_FILE"\n'
                "mn_prepare_runtime_podman() { :; }; mn_check_native_sandbox() { :; }\nmn_begin_runtime_install; echo continued",
                "test",
                str(DEPLOY / script),
            ],
            env={
                **os.environ,
                "PATH": f"{bin_dir}:{os.environ['PATH']}",
                "TMPDIR": str(temp),
                "CALLS": str(calls),
                "SPEC": str(spec),
                "ENV_FILE": str(env_file),
                "GPUS": str(gpus),
                "HOST_OS": host,
                "SUDO_WORKS": sudo,
                "HAS_SERVICE": service,
                **env,
            },
            capture_output=True,
            text=True,
            timeout=30,
        )
        # A GPU problem never stops an install, and the check leaves no files.
        assert result.returncode == 0, result.stdout + result.stderr
        assert "continued" in result.stdout
        assert list(temp.iterdir()) == []
        return result.stdout, calls.read_text()

    run.spec, run.env_file, run.gpus = spec, env_file, gpus
    return run


@pytest.mark.parametrize("script", ["install.sh", "install_dev.sh"])
def test_both_installers_apply_the_setting_podman_4_needs(check, script):
    check.spec.write_text("additionalGids:\n")
    check.env_file.write_text("# NVIDIA settings")
    out, calls = check(script)
    assert check.env_file.read_text() == f"# NVIDIA settings\n{NAME}={FLAG}\n"
    assert "restart nvidia-cdi-refresh.service" in calls
    assert "available to Podman" in out and "warning" not in out


def test_a_second_install_changes_nothing(check):
    check.spec.write_text("additionalGids:\n")
    check()
    before = check.env_file.read_text()
    _, calls = check()
    assert check.env_file.read_text() == before
    assert calls.count("\nsystemctl restart nvidia-cdi-refresh.service") == 1


def test_flags_that_are_already_set_are_kept(check):
    check.spec.write_text("additionalGids:\n")
    check.env_file.write_text(f'{NAME}="disable-nvsandboxutils"\n')
    check()
    assert check.env_file.read_text().splitlines()[-1] == (
        f"{NAME}=disable-nvsandboxutils,{FLAG}"
    )


def test_a_setting_that_was_not_applied_yet_only_restarts_the_service(check):
    check.spec.write_text("additionalGids:\n")
    check.env_file.write_text(f"{NAME}={FLAG}\n")
    out, calls = check()
    assert check.env_file.read_text() == f"{NAME}={FLAG}\n"
    assert "tee" not in calls and "available to Podman" in out


def test_a_working_gpu_is_left_alone(check):
    check.spec.write_text("cdiVersion: 0.5.0\n")
    out, calls = check()
    assert "sudo" not in calls and not check.env_file.exists()
    assert "warning" not in out


@pytest.mark.parametrize(
    "spec, options",
    [
        ("additionalGids:\n", {"sudo": "no"}),
        ("additionalGids:\n", {"service": "no"}),
        (None, {}),
    ],
)
def test_an_unavailable_gpu_is_reported(check, spec, options):
    if spec:
        check.spec.write_text(spec)
    out, _ = check(**options)
    assert "GPU jobs won't run here" in out and "README" in out
    assert not check.env_file.exists()


@pytest.mark.parametrize(
    "options", [{"host": "Darwin"}, {"CONTAINER_HOST": "ssh://10.0.0.4"}, {}]
)
def test_other_computers_are_not_checked(check, options):
    if not options:
        check.gpus.rmdir()
    out, calls = check(**options)
    assert calls == "" and "warning" not in out
