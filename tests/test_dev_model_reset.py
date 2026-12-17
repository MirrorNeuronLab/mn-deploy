import json
import os
import subprocess
from pathlib import Path

import pytest


INSTALLER = Path(__file__).resolve().parents[1] / "install_dev.sh"


@pytest.mark.parametrize(
    "mode,flags,answer,clears_runtime,clears_models,container_owned",
    [
        ("local", ["--reset"], "YES", True, False, False),
        ("github", ["--reset"], "YES", True, False, True),
        ("local", ["--reset", "--clear-models"], "YES", True, True, False),
        ("local", ["--clear-models"], "YES", False, True, False),
        ("github", ["--clear-models"], "yes", False, False, False),
    ],
)
def test_developer_model_reset(
    tmp_path, mode, flags, answer, clears_runtime, clears_models, container_owned
):
    runtime = tmp_path / "runtime home"
    registry = runtime / "models/registry.json"
    cached_models = [
        runtime / "models/llama.cpp/model/cache/weights.gguf",
        runtime / "models/payloads/model/model.gguf",
        runtime / "model-runners/runner/models/blobs/weights.gguf",
    ]
    runtime_file = runtime / ".runtime-data"
    runner = runtime / "model-runners/runner/model-runner"
    for path in [*cached_models, runtime_file, runner, registry]:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("fixture")
    registry.write_text(json.dumps({"models": {}}))

    podman = tmp_path / "podman"
    podman.write_text(
        r"""#!/bin/sh
printf '%s\n' "$*" >> "$TEST_PODMAN_LOG"
case "$*" in
  'ps -aq --filter label=io.mirrorneuron.model.home='*) echo owned-model ;;
  'volume ls -q --filter label=io.mirrorneuron.model.home='*) echo owned-model-cache ;;
  'ps --format '*) echo mirror-neuron-redis ;;
  'volume inspect mirror-neuron_redis-data') exit 0 ;;
  'volume inspect '*|'container inspect '*) exit 1 ;;
esac
"""
    )
    podman.chmod(0o755)
    if container_owned:
        rm = tmp_path / "rm"
        rm.write_text(
            r"""#!/bin/sh
if [ "${TEST_CONTAINER_CLEANUP:-}" != Y ] && [ "$*" = "-rf -- $MN_HOME/.runtime-data" ]; then
  exit 1
fi
exec /bin/rm "$@"
"""
        )
        rm.chmod(0o755)
    log = tmp_path / "podman.log"
    result = subprocess.run(
        [
            "bash",
            "-c",
            r"""
source "$1"
shift
mn_sdk_manifest() { :; }
mn_preflight_reset() { :; }
mn_ensure_podman_for_install() { :; }
mn_reset_verify_container_home_or_exit() { :; }
mn_reset_host_processes_or_exit() { :; }
mn_anonymous_podman() {
  while [ "$1" != -ec ]; do shift; done
  printf 'Container cleanup\n' >> "$TEST_PODMAN_LOG"
  TEST_CONTAINER_CLEANUP=Y sh -ec "$2" reset "$MN_HOME"
}
run_install_local() { printf 'Install dispatched\n'; }
run_install_github() { printf 'Install dispatched\n'; }
mn_install_main "$@"
""",
            "test",
            str(INSTALLER),
            "--mode",
            mode,
            "--yes",
            *flags,
        ],
        env={
            **os.environ,
            "MN_HOME": str(runtime),
            "TEST_PODMAN_LOG": str(log),
            "PATH": f"{tmp_path}:{os.environ['PATH']}",
        },
        input=f"{answer}\n",
        capture_output=True,
        text=True,
        start_new_session=True,
        timeout=15,
    )
    assert result.returncode == 0, result.stdout + result.stderr
    commands = log.read_text() if log.exists() else ""
    assert runtime_file.exists() == (not clears_runtime)
    assert ("Install dispatched" in result.stdout) == clears_runtime
    assert ("FLUSHALL" in commands) == clears_runtime
    assert ("volume rm -f mirror-neuron_redis-data" in commands) == clears_runtime
    assert ("Container cleanup" in commands) == container_owned
    assert ("rm -f owned-model\n" in commands) == (clears_runtime or clears_models)
    assert ("volume rm owned-model-cache\n" in commands) == clears_models
    assert all(path.exists() != clears_models for path in cached_models)
    assert registry.exists() == (not (clears_runtime and clears_models))
    assert runner.exists() == registry.exists()
