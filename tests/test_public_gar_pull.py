"""Offline Podman registry and connection contracts."""

import json
import os
from pathlib import Path
import re
import subprocess
import sys

import pytest

DEPLOY = Path(__file__).resolve().parents[1]
SOURCE = (DEPLOY / "install.sh").read_text() + (DEPLOY / "install_dev.sh").read_text()
PUBLIC = "us-central1-docker.pkg.dev/mirrorneuron-public-packages/mirrorneuron-runtime/"


def function(name):
    pattern = (
        r"^(?P<indent>[ \t]*)function "
        + re.escape(name)
        + r"\(\) [({]\n.*?^(?P=indent)[})](?=\n)"
    )
    return [match.group() for match in re.finditer(pattern, SOURCE, re.M | re.S)]


@pytest.mark.parametrize(
    ("connection", "memory", "setup_status", "build_status", "uses_swap"),
    [
        ("", "2048", 0, 0, True),
        ("small-root", "2048", 0, 17, True),
        ("small", "2048", 1, 0, True),
        ("small", "8192", 0, 0, False),
        ("remote", "2048", 0, 0, False),
    ],
)
@pytest.mark.parametrize("mirror", ["", "https://mirror.example"])
def test_local_image_build_memory(
    tmp_path, connection, memory, setup_status, build_status, uses_swap, mirror
):
    script = r"""
uname() { echo Darwin; }
podman() {
  case "$1 $2" in
    'system connection')
      echo 'true true small ssh://core@127.0.0.1:1000/socket'
      echo 'false true small-root ssh://root@127.0.0.1:1000/socket'
      echo 'false false remote ssh://root@somewhere/socket';;
    'machine inspect') [ "${!#}" = small ] && echo "$TEST_MEMORY";;
    'machine ssh')
      [ "$3 $4 $5" = '--username root small' ] || return 2
      echo setup >&2
      [ "$TEST_SETUP" = 0 ] || return "$TEST_SETUP"
      echo ready
      cat >/dev/null
      echo released >&2;;
    *) return 2;;
  esac
}
mn_build_with_registry_auth() {
  printf 'build <%s>\n' "$@"
  return "$TEST_BUILD"
}
curl() { :; }
mn_build_runtime_image 'source path'
"""
    result = subprocess.run(
        [
            "bash",
            "-eu",
            "-c",
            function("mn_debian_mirror")[0]
            + "\n"
            + function("mn_build_with_debian_mirror")[0]
            + "\n"
            + function("mn_build_runtime_image")[0]
            + "\n"
            + script,
        ],
        env={
            **os.environ,
            "TMPDIR": str(tmp_path),
            "CONTAINER_HOST": "",
            "CONTAINER_CONNECTION": connection,
            "MN_DEBIAN_MIRROR": mirror,
            "TEST_MEMORY": memory,
            "TEST_SETUP": str(setup_status),
            "TEST_BUILD": str(build_status),
        },
        capture_output=True,
        text=True,
        timeout=5,
    )
    assert result.returncode == (setup_status or build_status), result.stderr
    assert ("build <source path>" in result.stdout) == (setup_status == 0)
    assert ("build <--build-arg>" in result.stdout) == (
        bool(mirror) and setup_status == 0
    )
    if mirror and setup_status == 0:
        assert f"build <DEBIAN_MIRROR={mirror}>" in result.stdout
    assert ("setup" in result.stderr) == uses_swap
    assert ("released" in result.stderr) == (uses_swap and setup_status == 0)
    assert list(tmp_path.iterdir()) == []


@pytest.mark.parametrize(
    "configured,reachable,expected",
    [
        ("", "deb.debian.org", ""),
        ("", "debian.csail.mit.edu", "http://debian.csail.mit.edu"),
        ("", "neither", ""),
        ("http://mirror.example", "neither", "http://mirror.example"),
    ],
)
def test_debian_mirror_falls_back_when_the_cdn_is_unreachable(
    configured, reachable, expected
):
    script = 'curl() { case "$*" in *"//$REACHABLE/"*) ;; *) return 28;; esac; }\n'
    result = subprocess.run(
        [
            "bash",
            "-eu",
            "-c",
            function("mn_debian_mirror")[0] + "\n" + script + "mn_debian_mirror",
        ],
        env={**os.environ, "MN_DEBIAN_MIRROR": configured, "REACHABLE": reachable},
        capture_output=True,
        text=True,
        timeout=5,
    )
    assert (result.returncode, result.stdout) == (0, expected), result.stderr


@pytest.mark.parametrize(
    "choices,results,expected,builds",
    [
        (("", "http://mirror.example"), (0,), 0, [""]),
        (("", "http://mirror.example"), (100, 0), 0, ["", "http://mirror.example"]),
        (("http://mirror.example", ""), (100, 0), 0, ["http://mirror.example", ""]),
        (("", "http://mirror.example"), (100, 7), 7, ["", "http://mirror.example"]),
        (("", ""), (100,), 100, [""]),
        (("http://mirror.example",) * 2, (100,), 100, ["http://mirror.example"]),
    ],
)
def test_image_build_retries_only_when_the_debian_mirror_changed(
    tmp_path, choices, results, expected, builds
):
    for name, values in (("choices", choices), ("results", results)):
        (tmp_path / name).write_text("".join(f"{value}\n" for value in values))
    script = r"""
take() { head -n 1 "$1"; tail -n +2 "$1" >"$1.rest"; mv "$1.rest" "$1"; }
mn_debian_mirror() { take choices; }
mn_build_with_registry_auth() {
  printf '<%s>' "$@"
  echo
  return "$(take results)"
}
mn_build_with_debian_mirror 'source path'
"""
    result = subprocess.run(
        [
            "bash",
            "-eu",
            "-c",
            function("mn_build_with_debian_mirror")[0] + "\n" + script,
        ],
        cwd=tmp_path,
        capture_output=True,
        text=True,
        timeout=5,
    )
    assert result.returncode == expected, result.stderr
    assert result.stdout.splitlines() == [
        (f"<--build-arg><DEBIAN_MIRROR={mirror}>" if mirror else "") + "<source path>"
        for mirror in builds
    ]
    assert ("Retrying" in result.stderr) == (len(builds) == 2)


def run_pull(tmp_path, *, target="core", host="", connection="", status=0, image=None):
    authfile = tmp_path / "caller auth.json"
    original = '{"credHelpers":{"us-central1-docker.pkg.dev":"gcloud"}}'
    authfile.write_text(original)
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    podman = bin_dir / "podman"
    podman.write_text(f"""#!{sys.executable}
import json, os, pathlib, sys
args = sys.argv[1:]
if args[0] == 'pull':
    authfile = args[args.index('--authfile')+1] if '--authfile' in args else os.environ['REGISTRY_AUTH_FILE']
    record = dict(image=args[-1], authfile=authfile, auth=json.loads(pathlib.Path(authfile).read_text()),
                  host=os.environ.get('CONTAINER_HOST'), connection=os.environ.get('CONTAINER_CONNECTION'))
    with open(os.environ['TEST_LOG'], 'a') as log:
        print(json.dumps(record), file=log)
    sys.exit(int(os.environ['TEST_STATUS']))
elif args[:2] == ['image', 'inspect']:
    fmt = args[3]
    if 'image.version' in fmt: print('v1.3.57')
    elif 'image.revision' in fmt: print('revision')
    elif 'RepoDigests' in fmt: print(args[-1] + '@sha256:' + 'a' * 64)
elif args[0] == 'run':
    # Run the program that the container would, with the container's environment.
    entry = args.index('--entrypoint')
    with open(os.environ['TEST_LOG'] + '.run', 'a') as log:
        print(json.dumps(args[:entry + 3]), file=log)
    passed = dict(args[i + 1].split('=', 1) for i in range(entry) if args[i] == '--env' and '=' in args[i + 1])
    os.execve(args[entry + 1], ['bash', *args[entry + 3:]], {{**os.environ, **passed}})
""")
    podman.chmod(0o755)
    python = bin_dir / "python3"
    python.write_text(f'#!/bin/sh\nexec "{sys.executable}" "$@"\n')
    python.chmod(0o755)
    selected_image = (
        image
        or PUBLIC
        + ("mirror-neuron-core" if target == "core" else "membrane-context-engine")
        + ":v1.3.57"
    )
    script = "exec 3>&2\n"
    for name in ("mn_run_logged", "mn_anonymous_podman", "mn_pull_public_gar_image"):
        script += "\n".join(function(name)) + "\n"
    if target == "core":
        for name in ("mn_container_command", "install_core_from_gar"):
            script += "\n".join(function(name)) + "\n"
        script += "mn_resolve_podman_socket() { echo /run/test/podman.sock; }\n"
        script += 'core_gar_image_for_tag() { printf "%s" "$TEST_IMAGE"; }\n'
        call = "install_core_from_gar"
    else:
        script += "\n".join(function("pull_context_engine_image")) + "\n"
        script += 'mn_read_env_value() { printf "%s" "$TEST_IMAGE"; }\n'
        call = "pull_context_engine_image"
    script += """
print_detail() { :; }
print_error() { echo "$*" >&2; }
print_success() { :; }
print_warning() { :; }
runtime_compose() { echo "compose:$*"; }
"""
    script += call + "\n"
    result = subprocess.run(
        ["bash", "-euc", script],
        capture_output=True,
        text=True,
        timeout=10,
        env={
            **os.environ,
            "PATH": f"{bin_dir}:{os.environ['PATH']}",
            "MN_INSTALL_VERBOSE": "N",
            "MN_INSTALL_ROLE": "full",
            "MN_PYTHON_BIN": sys.executable,
            "REGISTRY_AUTH_FILE": str(authfile),
            "CONTAINER_HOST": host,
            "CONTAINER_CONNECTION": connection,
            "TEST_STATUS": str(status),
            "TEST_LOG": str(tmp_path / "log"),
            "TEST_IMAGE": selected_image,
            "CORE_RELEASE_TAG": "v1.3.57",
            "INSTALL_DIR": str(tmp_path / "installed"),
            "INSTALL_METADATA_FILE": str(tmp_path / "installed/metadata.json"),
            "RUNTIME_COMPOSE_ENV": "unused",
            "TMPDIR": str(tmp_path),
        },
    )
    assert authfile.read_text() == original
    assert (tmp_path / "log").exists(), result.stderr
    records = [json.loads(line) for line in (tmp_path / "log").read_text().splitlines()]
    return result, records, authfile


@pytest.mark.parametrize("target", ["core", "membrane"])
@pytest.mark.parametrize(
    "host,connection", [("", ""), ("ssh://compute", ""), ("", "podman-machine-default")]
)
def test_public_pulls_bypass_helpers_and_preserve_connection(
    tmp_path, target, host, connection
):
    result, records, authfile = run_pull(
        tmp_path, target=target, host=host, connection=connection
    )
    assert result.returncode == 0, result.stderr
    assert len(records) == 1
    record = records[0]
    assert record["host"] == host
    assert record["connection"] == connection
    assert record["auth"] == {"auths": {}}
    assert record["authfile"] != str(authfile)
    assert not Path(record["authfile"]).exists()
    if target == "core":
        metadata = json.loads((tmp_path / "installed/metadata.json").read_text())
        assert metadata["core_image_digest"] == "sha256:" + "a" * 64
        # The host may have no Python, so the pulled image writes this file.
        run = json.loads((tmp_path / "log.run").read_text())
        home = tmp_path / "installed"
        assert run[-1] == record["image"] and "--pull=never" in run
        assert f"{home}:{home}:rw" in run


@pytest.mark.parametrize("target", ["core", "membrane"])
def test_public_pull_failure_cleans_config_and_stops(tmp_path, target):
    result, records, _ = run_pull(tmp_path, target=target, status=7)
    assert result.returncode != 0
    assert "Could not pull" in result.stderr
    assert len(records) == 1
    assert not Path(records[0]["authfile"]).exists()
    assert not (tmp_path / "installed/metadata.json").exists()


def test_private_core_override_keeps_credentials(tmp_path):
    result, records, authfile = run_pull(
        tmp_path, image="private.example/core:v1.3.57", host="ssh://private"
    )
    assert result.returncode == 0, result.stderr
    assert records[0]["authfile"] == str(authfile)
    assert records[0]["host"] == "ssh://private"


@pytest.mark.parametrize(
    "first_status,first_error,anonymous_status,should_retry",
    [
        (0, "", 0, False),
        (
            125,
            "Error: error getting credentials - err: exit status 1, out: ``",
            0,
            True,
        ),
        (
            125,
            "Error: error getting credentials - err: exit status 1, out: ``",
            9,
            True,
        ),
        (125, "Error: failed to build stage", 0, False),
    ],
)
def test_source_build_retries_only_a_client_credential_failure(
    tmp_path, first_status, first_error, anonymous_status, should_retry
):
    script = "\n".join(
        function("mn_anonymous_podman") + function("mn_build_with_registry_auth")
    )
    script += r"""
podman() {
  [ "$1" = build ] || return 91
  shift
  if [ "$1" = --authfile ]; then
    echo "$2" > "$TMPDIR/used-authfile"
    cat "$2" > "$TMPDIR/auth-used.json"
    shift 2
    status=$ANONYMOUS_STATUS
  else
    [ "$REGISTRY_AUTH_FILE" = "$TMPDIR/caller.json" ] || return 92
    printf '%s\n' "$FIRST_ERROR" >&2
    status=$FIRST_STATUS
  fi
  [ "$#" = 3 ] && [ "$1" = --target ] && [ "$2" = runtime ] && [ "$3" = "a project" ] || return 93
  echo build >> "$TMPDIR/calls"
  return "$status"
}
mn_build_with_registry_auth --target runtime "a project"
"""
    caller = tmp_path / "caller.json"
    caller.write_text('{"credHelpers":{"private.example":"test"}}')
    result = subprocess.run(
        ["bash", "-euc", script],
        text=True,
        capture_output=True,
        env={
            **os.environ,
            "REGISTRY_AUTH_FILE": str(caller),
            "MN_BUILD_REGISTRY_AUTH": "Y",
            "TMPDIR": str(tmp_path),
            "FIRST_STATUS": str(first_status),
            "FIRST_ERROR": first_error,
            "ANONYMOUS_STATUS": str(anonymous_status),
        },
    )
    assert result.returncode == (anonymous_status if should_retry else first_status), (
        result.stderr
    )
    assert (tmp_path / "calls").read_text().splitlines() == ["build"] * (
        2 if should_retry else 1
    )
    if should_retry:
        assert json.loads((tmp_path / "auth-used.json").read_text()) == {"auths": {}}
        assert not Path((tmp_path / "used-authfile").read_text().strip()).exists()
    if result.returncode:
        assert first_error in result.stderr
    assert not list(tmp_path.glob("mn-podman-build.*"))


def test_source_build_is_anonymous_by_default(tmp_path):
    """Local source builds never consult credential helpers such as gcloud."""
    script = "\n".join(
        function("mn_anonymous_podman") + function("mn_build_with_registry_auth")
    )
    script += r"""
podman() {
  [ "$1 $2" = "build --authfile" ] || return 91
  cat "$3" > "$TMPDIR/auth-used.json"
  echo build >> "$TMPDIR/calls"
}
mn_build_with_registry_auth --target runtime "a project"
"""
    caller = tmp_path / "caller.json"
    caller.write_text('{"credHelpers":{"us-central1-docker.pkg.dev":"gcloud"}}')
    env = {**os.environ, "REGISTRY_AUTH_FILE": str(caller), "TMPDIR": str(tmp_path)}
    env.pop("MN_BUILD_REGISTRY_AUTH", None)
    result = subprocess.run(
        ["bash", "-euc", script], text=True, capture_output=True, env=env
    )
    assert result.returncode == 0, result.stderr
    assert (tmp_path / "calls").read_text().splitlines() == ["build"]
    assert json.loads((tmp_path / "auth-used.json").read_text()) == {"auths": {}}
